# Docker

Команды из корня репозитория. Нужны Docker с Compose и curl.

## Запуск

```bash
cp .env.example .env
docker compose up -d --build --wait
curl 127.0.0.1:8067/
curl -X POST 127.0.0.1:8067/increment
docker compose logs
```

Порт и приветствие задаются в `.env`: `APP_PORT=8067`, `GREETING="Counter 67"`.
При смене порта поменяйте его и в curl.
`docker compose down` останавливает проект, сохраняя данные.
`docker compose down -v` удаляет ещё и данные.

Для этапа с SQLite вместо основного Compose-файла:

```bash
docker compose down
docker compose -p homework3-sqlite -f compose.sqlite.yaml up -d --build --wait
docker compose -p homework3-sqlite -f compose.sqlite.yaml down
```

## Проверка

Скрипт сам выбирает свободный порт. Запуск из Bash:

```bash
chmod +x scripts/check.sh
mkdir -p reports
./scripts/check.sh > reports/check-1.log 2>&1 &&
./scripts/check.sh > reports/check-2.log 2>&1
```

Копия данных Redis остаётся в `artifacts/`. Тестовые контейнеры и volume'ы удаляются.

## Отчёт

22.11.2026 оба запуска завершились с PASS:
[первый](reports/check-1.log), [второй](reports/check-2.log).

После `docker run` счётчик изменился с 0 на 1, логи получены через `docker logs`.
С SQLite после `down` и `up` значение 1 сохранилось.
С Redis семь POST дали 7. После пересоздания app и после `down`/`up` без `-v` осталось 7.
После `docker compose stop redis`: `/healthz` - 200, `/readyz` и POST - 503.
После `docker compose start redis` без перезапуска app: GET - 7, следующий POST - 8.
Проверены UID 67, read-only, лимиты 256 МиБ и 1 CPU, архив данных и удаление volume'ов.
