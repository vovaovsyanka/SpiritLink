#!/bin/bash
# Один раз, со своего компьютера (Git Bash, из корня репозитория): загружает веса BERT в «Package Registry» проекта GitLab.
#   bash deploy/upload-bert-weights.sh <ID проекта> [папка с весами]
# Скрипт сам спросит токен (ввод не отображается). Токен — Project Access Token проекта (Settings -> Access tokens)
# или Personal Access Token с правом api. Токен никуда не сохраняется; не вставляйте его в файлы репозитория.
#
# Большой файл весов (1,6 ГБ) режется на куски по 200 МБ: сервер GitLab может не принять один файл такого размера.
# ВМ при первой выкладке скачивает куски, склеивает их и сверяет контрольную сумму (deploy/fetch-models.sh).
set -euo pipefail
PROJECT_ID="${1:?укажите ID проекта GitLab: bash deploy/upload-bert-weights.sh <ID>}"
SRC="${2:-bek-project/models/rosberta}"
read -rsp "Вставьте токен GitLab (символы не отображаются) и нажмите Enter: " TOKEN
echo
[ -n "$TOKEN" ] || { echo "Токен пустой"; exit 1; }
GITLAB="${GITLAB_URL:-https://gitlab.kseoni.ch}"
VERSION="${BERT_PACKAGE_VERSION:-1.0.0}"
URL="$GITLAB/api/v4/projects/$PROJECT_ID/packages/generic/rosberta/$VERSION"

[ -f "$SRC/model.safetensors" ] || { echo "Нет файла $SRC/model.safetensors"; exit 1; }

upload() {   # upload <файл> <имя в пакете>
    echo "Загружаю $2 ..."
    if ! curl -fsS --retry 3 --header "PRIVATE-TOKEN: $TOKEN" --upload-file "$1" "$URL/$2"; then
        echo "ОШИБКА при загрузке $2 (401 — неверный токен или нет права api, 404 — неверный ID проекта, 413 — файл слишком большой)"
        exit 1
    fi
    echo
}

for file in config.json tokenizer.json tokenizer_config.json vocab.json merges.txt special_tokens_map.json; do
    if [ -f "$SRC/$file" ]; then upload "$SRC/$file" "$file"; fi
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "Режу model.safetensors на куски и считаю контрольную сумму..."
(cd "$SRC" && sha256sum model.safetensors) > "$TMP/model.safetensors.sha256"
split -b 200M -d -a 2 "$SRC/model.safetensors" "$TMP/model.safetensors.part"
(cd "$TMP" && ls model.safetensors.part[0-9]*) > "$TMP/model.safetensors.parts"

upload "$TMP/model.safetensors.sha256" model.safetensors.sha256
for part in $(cat "$TMP/model.safetensors.parts"); do
    upload "$TMP/$part" "$part"
done
upload "$TMP/model.safetensors.parts" model.safetensors.parts   # список кусков — последним: по нему ВМ понимает, что загрузка полная

echo "Готово. Пакет rosberta виден в проекте GitLab: Deploy -> Package registry."
