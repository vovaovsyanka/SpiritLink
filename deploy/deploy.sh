#!/bin/bash
# Выкладка SpiritLink на ВМ. Запускается заданием CI deploy на deploy-раннере (shell-раннер на самой ВМ).
#
# Что делает: проверяет доступ к LLM-сервису, при первой выкладке скачивает веса BERT, пишет файл настроек .env
# из переменных CI, достаёт готовые образы из registry (на ВМ ничего не собирается), поднимает compose
# и проверяет, что сервис отвечает (smoke-проверка).
#
# Из окружения CI приходят: CI_REGISTRY, CI_REGISTRY_USER, CI_REGISTRY_PASSWORD, CI_REGISTRY_IMAGE, IMAGE_TAG
# и переменные проекта (Settings -> CI/CD -> Variables): POSTGRES_PASSWORD, необязательные OLLAMA_MODELS, OLLAMA_CONCURRENCY.
set -euo pipefail

PASSWORD="${POSTGRES_PASSWORD:?не задана переменная CI POSTGRES_PASSWORD (Settings -> CI/CD -> Variables)}"
IMAGE_TAG="${IMAGE_TAG:?не задан тег образа}"
PORT=8082
DIR="/srv/app/spiritlink"               # постоянный каталог: рабочая папка задания CI стирается при каждом запуске
MODELS_DIR="$DIR/models"                 # веса BERT
LLM_ENV_FILE="/etc/vmpanel-llm.env"      # адрес и ключ LLM-сервиса; файл пишет VM Panel, когда администратор включит доступ

echo "== Выкладка SpiritLink: образы с тегом $IMAGE_TAG =="

# 1. Доступ к LLM-сервису. Без него приложение не стартует, поэтому проверяем сразу и пишем понятную ошибку.
if [ ! -r "$LLM_ENV_FILE" ]; then
    echo "ОШИБКА: нет файла $LLM_ENV_FILE (или его нельзя прочитать)."
    echo "Его пишет VM Panel, когда администратор включит ВМ доступ к LLM-сервису (карточка ВМ -> вкладка «LLM»)."
    exit 1
fi
(
    set -a; . "$LLM_ENV_FILE"; set +a
    echo "LLM-сервис: $OPENAI_BASE_URL. Модели, которые он отдаёт этой ВМ:"
    # Ключ в лог не печатаем: только список имён моделей
    models="$(curl -fsS --max-time 20 "$OPENAI_BASE_URL/models" -H "Authorization: Bearer $OPENAI_API_KEY")" \
        || { echo "ОШИБКА: LLM-сервис не ответил (см. сообщение curl выше: 401/403 — ключ, иначе — сеть)"; exit 1; }
    echo "$models" | grep -o '"id" *: *"[^"]*"' | sed 's/.*: *"\(.*\)"/   \1/' || echo "   (список пуст)"
)

# 2. Веса BERT должны лежать на ВМ (при первой выкладке скачиваются из пакетов GitLab)
bash deploy/fetch-models.sh "$MODELS_DIR"

# 3. Файлы сервиса
install -d -m 700 "$DIR"
cp compose.yml "$DIR/"

# 4. Настройки. umask 077: файл с паролем читает только владелец
(
    umask 077
    {
        echo "WEB_PORT=$PORT"
        echo "POSTGRES_PASSWORD=$PASSWORD"
        echo "MODELS_DIR=$MODELS_DIR"
        echo "APP_IMAGE=$CI_REGISTRY_IMAGE/app:$IMAGE_TAG"
        echo "WEB_IMAGE=$CI_REGISTRY_IMAGE/web:$IMAGE_TAG"
        echo "LLM_BACKEND=ollama"
        echo "LLM_ENV_FILE=$LLM_ENV_FILE"
        echo "OLLAMA_CONCURRENCY=${OLLAMA_CONCURRENCY:-8}"
        echo "OLLAMA_MODELS=${OLLAMA_MODELS:-}"
    } > "$DIR/.env"
)

# 5. Образы из registry и запуск. --wait ждёт, пока healthcheck'и всех контейнеров станут healthy
#    (app здоров, когда загружен BERT и прогреты языковые модели — это может занять несколько минут).
echo "$CI_REGISTRY_PASSWORD" | docker login -u "$CI_REGISTRY_USER" --password-stdin "$CI_REGISTRY"
cd "$DIR"
docker compose pull web app
if ! docker compose up -d --remove-orphans --wait --wait-timeout 900; then
    echo "ОШИБКА: контейнеры не стали healthy. Последние строки журнала бэкенда:"
    docker compose ps
    docker compose logs --tail 80 app
    exit 1
fi

# 6. Smoke-проверка: сервис действительно отвечает на порту ВМ
cd - >/dev/null
bash deploy/smoke.sh "http://127.0.0.1:$PORT"

# Старые версии образов удаляем: каждая весит около 2 ГБ, а диск ВМ — 30 ГБ.
# -a: удаляются все образы, которыми не пользуется ни один контейнер (работающие не трогаются;
# для отката старая версия снова скачается из registry).
docker image prune -af >/dev/null
# Временный пароль registry из задания на ВМ не храним
docker logout "$CI_REGISTRY" >/dev/null
echo "== SpiritLink выложен: тег $IMAGE_TAG, порт $PORT =="
