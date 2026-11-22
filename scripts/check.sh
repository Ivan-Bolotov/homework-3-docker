#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

STAGE="подготовка"
PROJECT="hw3-check-$(date +%s)-$$-${RANDOM}"
SQLITE_PROJECT="${PROJECT}-sqlite"
SINGLE="${PROJECT}-single"
export APP_IMAGE="${PROJECT}-app:check"
export APP_PORT=0
export GREETING="Counter 67"
N=7
TMP_DIR=""
BACKUP=""

compose() {
    docker compose --project-directory "$ROOT" --env-file "$ROOT/.env.example" \
        -p "$PROJECT" -f "$ROOT/compose.yaml" "$@"
}

sqlite_compose() {
    docker compose --project-directory "$ROOT" --env-file "$ROOT/.env.example" \
        -p "$SQLITE_PROJECT" -f "$ROOT/compose.sqlite.yaml" "$@"
}

cleanup() {
    local code=$?
    local failed=0
    trap - EXIT ERR INT TERM
    set +e
    if (( code != 0 )); then
        printf '\nОШИБКА: этап «%s», код %s\n' "$STAGE" "$code" >&2
        compose ps -a >&2
        compose logs --no-color --tail 30 >&2
    fi
    if docker container inspect "$SINGLE" >/dev/null 2>&1; then
        docker rm -f "$SINGLE" >/dev/null || failed=1
    fi
    sqlite_compose down -v --remove-orphans --timeout 10 || failed=1
    compose down -v --remove-orphans --timeout 10 || failed=1
    if docker image inspect "$APP_IMAGE" >/dev/null 2>&1; then
        docker image rm "$APP_IMAGE" >/dev/null || failed=1
    fi
    if [[ -n "$TMP_DIR" ]]; then
        rm -rf -- "$TMP_DIR"
    fi
    if (( code == 0 && failed != 0 )); then
        printf 'ОШИБКА: не удалось полностью очистить тестовые ресурсы\n' >&2
        code=1
    fi
    if (( code == 0 )); then
        printf '\nPASS: все проверки пройдены, тестовые ресурсы удалены.\n'
        printf 'Резервная копия: %s\n' "$BACKUP"
    fi
    exit "$code"
}

stage() {
    STAGE=$1
    printf '\n=== %s ===\n' "$STAGE"
}

die() {
    printf 'ОШИБКА: %s\n' "$*" >&2
    exit 1
}

command -v docker >/dev/null || die "не найден Docker"
command -v curl >/dev/null || die "не найден curl"
docker info >/dev/null || die "Docker Engine не запущен или недоступен"
docker compose version
TMP_DIR=$(mktemp -d)
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

request() {
    local method=$1 path=$2 expected=$3 code
    code=$(curl --noproxy '*' --silent --show-error --connect-timeout 2 --max-time 15 \
        -X "$method" -o "$TMP_DIR/body.json" -w '%{http_code}' "$BASE$path")
    printf '%s %s -> HTTP %s ' "$method" "$path" "$code"
    cat "$TMP_DIR/body.json"
    printf '\n'
    [[ "$code" == "$expected" ]] || die "ожидался HTTP $expected, получен $code"
}

wait_http() {
    local deadline=$((SECONDS + 60)) code
    while (( SECONDS < deadline )); do
        code=$(curl --noproxy '*' --silent --connect-timeout 1 --max-time 3 \
            -o /dev/null -w '%{http_code}' "$BASE/readyz") || code=000
        if [[ "$code" == 200 ]]; then
            return 0
        fi
        sleep 1
    done
    die "приложение не стало готовым за 60 секунд"
}

set_base() {
    local address
    address=$(docker port "$CID" 8000/tcp)
    [[ "$address" == 127.0.0.1:* ]] || die "неожиданный адрес порта: $address"
    BASE="http://$address"
    printf 'Адрес приложения: %s\n' "$BASE"
}

assert_count() {
    local expected=$1 storage=$2
    docker exec -i "$CID" python -c '
import json, sys
data = json.load(sys.stdin)
expected = int(sys.argv[1])
assert type(data.get("count")) is int and data["count"] == expected, data
assert data.get("greeting") == sys.argv[2], data
assert data.get("storage") == sys.argv[3], data
print("OK: count=", expected, ", storage=", sys.argv[3], sep="")
' "$expected" "$GREETING" "$storage" < "$TMP_DIR/body.json"
}

stage "сборка и проверка конфигураций"
printf 'Тестовый проект: %s\n' "$PROJECT"
compose config -q
sqlite_compose config -q
compose build app

stage "4 балла: один контейнер, приветствие, счётчик и логи"
docker run -d --name "$SINGLE" --publish 127.0.0.1::8000 \
    --env "GREETING=$GREETING" --env STORAGE=sqlite "$APP_IMAGE"
CID=$(docker inspect --format '{{.Id}}' "$SINGLE")
set_base
wait_http
request GET / 200
assert_count 0 sqlite
request POST /increment 200
assert_count 1 sqlite
docker logs "$SINGLE"
docker rm -f "$SINGLE"

stage "6 баллов: SQLite в именованном volume"
sqlite_compose up -d --wait --wait-timeout 60
CID=$(sqlite_compose ps -q app)
set_base
request GET / 200
assert_count 0 sqlite
request POST /increment 200
assert_count 1 sqlite
sqlite_compose down --timeout 10
sqlite_compose up -d --wait --wait-timeout 60
CID=$(sqlite_compose ps -q app)
set_base
request GET / 200
assert_count 1 sqlite
sqlite_compose down -v --remove-orphans --timeout 10

stage "8–10 баллов: новый Compose-проект с пустым Redis"
compose up -d --wait --wait-timeout 60
CID=$(compose ps -q app)
set_base
request GET / 200
assert_count 0 redis
for ((i = 1; i <= N; i++)); do
    request POST /increment 200
    assert_count "$i" redis
done

stage "ограничения процесса приложения"
uid=$(compose exec -T app python -c 'import os; print(os.getuid())')
[[ "$uid" != 0 && "$uid" =~ ^[0-9]+$ ]] || die "приложение запущено от root"
readonly_fs=$(docker inspect --format '{{.HostConfig.ReadonlyRootfs}}' "$CID")
memory=$(docker inspect --format '{{.HostConfig.Memory}}' "$CID")
cpus=$(docker inspect --format '{{.HostConfig.NanoCpus}}' "$CID")
[[ "$readonly_fs" == true ]] || die "корневая ФС доступна для записи"
(( memory > 0 && memory <= 268435456 )) || die "неверный лимит памяти: $memory"
(( cpus > 0 && cpus <= 1000000000 )) || die "неверный лимит CPU: $cpus"
printf 'UID=%s, ReadonlyRootfs=%s, Memory=%s bytes, NanoCpus=%s\n' \
    "$uid" "$readonly_fs" "$memory" "$cpus"
compose exec -T app python -c '
from pathlib import Path
try:
    Path("/tmp/hw3-write-probe").write_text("test")
except OSError as exc:
    import errno
    assert exc.errno == errno.EROFS, exc
    print("OK: попытка записи в /tmp отклонена: EROFS")
else:
    raise SystemExit("Ошибка: корневая файловая система доступна для записи")
'

stage "пересоздание только контейнера приложения"
old_cid=$CID
redis_cid=$(compose ps -q redis)
compose up -d --no-deps --force-recreate --wait --wait-timeout 60 app
CID=$(compose ps -q app)
[[ "$CID" != "$old_cid" ]] || die "контейнер app не пересоздан"
[[ "$(compose ps -q redis)" == "$redis_cid" ]] || die "контейнер Redis изменился"
set_base
request GET / 200
assert_count "$N" redis

stage "сохранность Redis после compose down и up без -v"
compose down --timeout 10
compose up -d --wait --wait-timeout 60
CID=$(compose ps -q app)
set_base
request GET / 200
assert_count "$N" redis

stage "остановка Redis: HTTP 200 для healthz и 503 для readyz и increment"
before_restart_cid=$CID
compose stop --timeout 10 redis
request GET /healthz 200
request GET /readyz 503
request POST /increment 503

stage "восстановление Redis без перезапуска приложения"
compose start redis
wait_http
[[ "$(compose ps -q app)" == "$before_restart_cid" ]] || die "приложение перезапустилось"
request GET / 200
assert_count "$N" redis
request POST /increment 200
assert_count "$((N + 1))" redis

stage "согласованная резервная копия всего каталога Redis"
mkdir -p "$ROOT/artifacts"
BACKUP="$ROOT/artifacts/${PROJECT}-redis.tar"
compose stop --timeout 10 app
compose stop --timeout 10 redis
compose run --rm -T --no-deps --entrypoint tar redis -C /data -cpf - . > "$BACKUP"
[[ -s "$BACKUP" ]] || die "резервная копия пуста"
printf 'Содержимое резервной копии:\n'
compose run --rm -T --no-deps --entrypoint tar redis -tvf - < "$BACKUP"

stage "удаление исходного тестового проекта вместе с volumes"
compose down -v --remove-orphans --timeout 10
