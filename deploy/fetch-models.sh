#!/bin/bash
# Кладёт веса BERT в каталог $1/rosberta, если их там ещё нет. Веса не публичные и в git не хранятся;
# их один раз загружают в «Package Registry» проекта GitLab (deploy/upload-bert-weights.sh), а отсюда скачивает ВМ.
# Большой файл весов лежит в пакете кусками: здесь они скачиваются, склеиваются и сверяются по контрольной сумме.
set -euo pipefail
DEST="${1:?укажите каталог для моделей}/rosberta"
VERSION="${BERT_PACKAGE_VERSION:-1.0.0}"
URL="$CI_API_V4_URL/projects/$CI_PROJECT_ID/packages/generic/rosberta/$VERSION"

if [ -f "$DEST/config.json" ] && [ -f "$DEST/model.safetensors" ] && { [ -f "$DEST/tokenizer.json" ] || [ -f "$DEST/vocab.json" ]; }; then
    echo "Веса BERT уже на месте: $DEST"
    exit 0
fi

get() {   # get <имя в пакете> <куда>
    curl -fsSL --retry 3 --header "JOB-TOKEN: ${CI_JOB_TOKEN:?нет CI_JOB_TOKEN}" -o "$2" "$URL/$1"
}

echo "Веса BERT не найдены в $DEST — скачиваю из пакетов GitLab (версия $VERSION)"
install -d -m 755 "$DEST"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

get model.safetensors.parts "$TMP/parts" \
    || { echo "ОШИБКА: в Package Registry проекта нет пакета rosberta $VERSION. Загрузите веса: deploy/upload-bert-weights.sh"; exit 1; }
get model.safetensors.sha256 "$TMP/model.safetensors.sha256"
for part in $(tr -d '\r' < "$TMP/parts"); do
    echo "  $part"
    get "$part" "$TMP/$part"
done
for part in $(tr -d '\r' < "$TMP/parts"); do cat "$TMP/$part"; done > "$TMP/model.safetensors"
(cd "$TMP" && tr -d '\r' < model.safetensors.sha256 | sha256sum -c -) || { echo "ОШИБКА: контрольная сумма весов не совпала"; exit 1; }

for file in config.json tokenizer.json tokenizer_config.json vocab.json merges.txt special_tokens_map.json; do
    get "$file" "$DEST/$file" || echo "  ($file в пакете нет — пропускаю)"
done
mv "$TMP/model.safetensors" "$DEST/model.safetensors"   # последним: пока его нет, выкладка считает веса не скачанными
echo "Веса BERT загружены в $DEST"
