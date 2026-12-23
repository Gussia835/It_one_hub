# It_one_hub

Учебный интеграционный контур Mealcard: пять сервисов, Kafka, PostgreSQL, Oracle
и централизованная конфигурация через `config-server` + HashiCorp Vault.

## Сервисы

| Каталог | Стек | Назначение |
|---|---|---|
| `App-adapter` | Spring Boot 3.2 | адаптер Kafka ↔ Oracle (GRU) |
| `app-changer` | Quarkus 3.40 (native) | обработка входящих событий, изменение балансов |
| `app-dispatcher` | Quarkus 3.40 (native) | маршрутизация счетов по датасорсам |
| `FoodCards-Publisher-System` | Spring Boot 3.2 | приём файлов (multipart/chunked/gRPC) и загрузка в БД |
| `Mealcard-File-Generator` | Java 21 (plain) | генерация тестовых файлов и счетов |
| `config-server` | Quarkus 4.0 (native) | выдача конфигов из Git + расшифровка секретов |
| `vault` | HashiCorp Vault 1.15 | KV v2 и Transit для секретов |

Все каталоги сервисов — git-сабмодули. Изменения в них коммитятся в их собственных репозиториях.

## Запуск

```bash
cp .env.example .env
```

Два варианта compose:

```bash
# 1. Базовый стек без централизованной конфигурации
docker compose -f docker-compose.yml up -d --build

# 2. Полный стек: Vault + config-server + вся инфраструктура и сервисы
docker compose -f docker-compose-config.yml up -d --build

# 3. Минимальный контур: PostgreSQL + config-server + generator + Prometheus + Grafana
docker compose -f docker-compose-generator.yml up -d --build
```

Файлы взаимоисключающие: имена контейнеров и порты совпадают.

После старта конфиг-сервер доступен на `http://localhost:8888`, Vault — `http://localhost:8200`.

| Сервис | Хост-порт |
|---|---|
| config-server | 8888 |
| Vault | 8200 |
| app-adapter | 8083 |
| app-changer | 8089 |
| app-dispatcher | 8088 |
| publisher (HTTP / gRPC) | 666 / 6666 |
| generator (HTTP / метрики) | 90 / 8090 |
| PostgreSQL / Oracle / Kafka | 5433 / 1521 / 9092 |

### Наблюдаемость (Prometheus + Grafana + Loki + Alloy + Tempo)

Метрики и логи поднимаются отдельным overlay-файлом поверх любого основного compose:

```bash
docker compose -f docker-compose-config.yml -f docker-compose-metrics.yml \
  --profile metrics up -d --build
```

Без `--profile metrics` overlay ничего не запускает и не меняет текущий стек.

| Сервис | Контейнер | Порты на хосте |
|---|---|---|
| Prometheus | `prometheus` | 9090 → 9090 |
| Grafana | `grafana` | 3000 → 3000 |
| kafka-exporter | `kafka-exporter` | 9308 → 9308 |
| Loki | `loki` | 3100 → 3100 |
| Grafana Alloy | `alloy` | 12345 → 12345 (UI/метрики) |
| Tempo (overlay `docker-compose-tracing.yml`) | `tempo` | 3200 (UI/API), 4317 (OTLP gRPC), 4318 (OTLP HTTP) |

Grafana: <http://localhost:3000>, логин `admin`, пароль — `GRAFANA_ADMIN_PASSWORD`
(по умолчанию `admin`). Через provisioning создаются datasources `Prometheus` (uid `prometheus`),
`Loki` (uid `loki`) и `Tempo` (uid `tempo`), папка `itone` с дашбордами `itone-overview`,
`itone-jvm`, `itone-pipeline`, `itone-logs` и правила алертов `ServiceDown`,
`HighHttpErrorRate`, `KafkaConsumerLagHigh`, `JvmHeapHigh`.

#### Логи: Loki + Grafana Alloy

`alloy` читает stdout/stderr всех контейнеров compose через Docker socket
(`/var/run/docker.sock:ro`) и отправляет их в `loki` (`http://loki:3100/loki/api/v1/push`).
Логи самих `alloy` и `loki` исключены из сбора, чтобы избежать петли. Данные Loki хранятся
в volume `loki_data` с retention 7 дней (`observability/loki/loki-config.yml`).

Метки потоков в Loki:

| Метка | Значение |
|---|---|
| `job` | `docker` |
| `service` | имя сервиса в docker compose (`app-changer`, `publisher`, ...) |
| `container` | имя контейнера |
| `compose_project` | имя compose-проекта |
| `level` | `INFO`, `WARN`, `ERROR`, `DEBUG`, `TRACE`, `FATAL` (если распознан из формата лога) |
| `env`, `project` | `local`, `itone-hub` (external labels) |

Дашборд `itone-logs` позволяет фильтровать логи по сервису и уровню и искать подстроку.
Примеры запросов в Explore (datasource Loki) или через API:

```bash
# все ERROR по app-changer за последний час
curl -G http://localhost:3100/loki/api/v1/query_range \
  --data-urlencode 'query={job="docker", service="app-changer", level="ERROR"}' \
  --data-urlencode 'limit=100'

# поиск подстроки по всем сервисам
curl -G http://localhost:3100/loki/api/v1/query_range \
  --data-urlencode 'query={job="docker"} |= "Kafka"'
```

Конфигурация: `observability/alloy/config.alloy`, `observability/loki/loki-config.yml`.

| Сервис | Endpoint метрик |
|---|---|
| app-adapter | `app_adapter:8083/actuator/prometheus` |
| publisher | `publisher:666/actuator/prometheus` |
| app-changer | `app_changer:8080/q/metrics` |
| app-dispatcher | `app_dispatcher:8080/q/metrics` |
| config-server | `config_server:8080/q/metrics` |
| generator | `generator:8090/actuator/prometheus` (бизнес-API остаётся на 90) |
| kafka-exporter | `kafka-exporter:9308/metrics` |

Бизнес-метрики используют префикс `itone_`: `itone_adapter_*`, `itone_changer_*`,
`itone_dispatcher_*`, `itone_publisher_*`, `itone_generator_*`. В теги попадают только
низкокардинальные значения (`result`, `reason`, `channel`, `target`, `db`, `found`).

#### Трейсинг: Grafana Tempo

Распределённый трейсинг поднимается отдельным overlay-файлом `docker-compose-tracing.yml`
(профиль `tracing`) поверх основного compose и метрик (Grafana нужна для просмотра):

```bash
docker compose -f docker-compose-config.yml \
  -f docker-compose-metrics.yml -f docker-compose-tracing.yml \
  --profile metrics --profile tracing up -d --build
```

Как работает:

- **Tempo** `grafana/tempo:2.6.1` — single-binary, хранит трейсы локально в томе `tempo_data`,
  retention 72 часа; принимает OTLP по gRPC (`4317`) и HTTP (`4318`), конфиг —
  `observability/tempo/tempo.yml`;
- микросервисы отправляют трейсы по OTLP:
  - Spring Boot (`app-adapter`, `publisher`) — `micrometer-tracing-bridge-otel`
    + `opentelemetry-exporter-otlp` (HTTP OTLP `http://tempo:4318/v1/traces`);
  - Quarkus (`app-changer`, `app-dispatcher`, `config-server`) — расширение
    `quarkus-opentelemetry` (OTLP gRPC `http://tempo:4317`);
  - `generator` — OpenTelemetry SDK + OTLP gRPC exporter, server-спаны HTTP-запросов
    и клиентские спаны отправки файлов/синхронизации;
- **Grafana** при провижининге получает datasource `Tempo` (uid `tempo`) с включёнными
  node graph и связками traces → logs (Loki) / traces → metrics (Prometheus).

Проверка:

```bash
curl -s http://localhost:3200/ready
curl -s http://localhost:3200/api/status/buildinfo
# Grafana → Explore → Tempo, либо http://localhost:3200
```

Без `--profile tracing` контейнер `tempo` не запускается; при остановленном Tempo сервисы
продолжают работать, а экспорт трейсов просто не доставляется (отключается переменной
`OTEL_SDK_DISABLED=true` / `TRACING_ENABLED=false`). Точка приёма OTLP переопределяется
переменными `OTEL_EXPORTER_OTLP_ENDPOINT` (Quarkus/generator) и
`OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` (Spring Boot).

## Централизованная конфигурация

`config-server` клонирует Git-репозиторий конфигов (`CONFIG_SERVER_GIT_REPO_URL`),
периодически синхронизирует его и отдаёт плоский набор свойств:

```
GET  /api/v1/config/{application}/{profile}   # например /api/v1/config/app-changer/docker
GET  /api/v1/config/{application}
POST /api/v1/config/refresh                   # принудительная синхронизация с Git
POST /api/v1/config/encrypt                   # Jasypt: plain -> ENC(...)
POST /api/v1/config/encrypt/vault             # Vault Transit: plain -> vault-transit:vault:v1:...
GET  /q/health/ready                          # readiness (репозиторий синхронизирован)
```

Структура репозитория конфигов и имена сервисов описаны в
[`config-server-repo/README.md`](config-server-repo/README.md). Шаблон конфигов
для этого проекта лежит в `config-server-repo/` — его нужно скопировать/запушить
в Git-репозиторий, на который смотрит `CONFIG_SERVER_GIT_REPO_URL`.

### Приоритет настроек

```
environment / System.getProperty  >  config-server  >  локальные application.yml|properties
```

То есть конфиг-сервер переопределяет файлы внутри образа, но не переменные
окружения из compose. Отключить интеграцию для сервиса: `SYS_CONFIG_ENABLED=false`.

### Клиенты по модулям

| Модуль | Механизм | Файл |
|---|---|---|
| App-adapter | Spring `EnvironmentPostProcessor` | `src/main/java/foodcards/adapter/config/ConfigServerEnvironmentPostProcessor.java` + `META-INF/spring.factories` |
| FoodCards-Publisher-System | Spring `EnvironmentPostProcessor` | `src/main/java/ru/mealcard/config/ConfigServerEnvironmentPostProcessor.java` + `META-INF/spring.factories` |
| app-changer | Quarkus `ConfigSource` (ordinal 260) | `src/main/java/ru/mealcard/config/ConfigServerConfigSource.java` + `META-INF/services/...ConfigSource` |
| app-dispatcher | Quarkus `ConfigSource` (ordinal 260) | то же |
| Mealcard-File-Generator | `ConfigServerBootstrap.load()` в `PropertyLoader` | `src/main/java/ru/mealcard/config/ConfigServerBootstrap.java` |

Общие переменные клиентов:

| Переменная | Назначение | По умолчанию |
|---|---|---|
| `SYS_CONFIG_SERVER_URL` | адрес config-server | `http://config-server:8080` |
| `SYS_CONFIG_ENABLED` | принудительное включение/выключение | включается при заданном URL |
| `SYS_CONFIG_PROFILE` | профиль конфигов | `docker` |
| `SYS_CONFIG_APPLICATION` | имя приложения в конфиг-репозитории | задано в коде клиента |
| `SYS_CONFIG_FAIL_FAST` | падать при недоступности сервера | `true` |
| `SYS_CONFIG_RETRIES` / `SYS_CONFIG_RETRY_DELAY_MS` | повторы подключения | `10` / `3000` |

Ограничение Quarkus: build-time свойства (`quarkus.datasource.db-kind`,
`quarkus.liquibase.*`, `quarkus.hibernate-orm.*`, `quarkus.native.*`) через runtime
`ConfigSource` не переопределяются — они фиксируются при сборке. Runtime-настройки
(`quarkus.http.*`, URL, топики, `app.*`) переопределяются.

## Секреты

Config-server разворачивает три формата ссылок прямо в значениях конфигов:

| Формат | Где хранится секрет |
|---|---|
| `vault:secret/data/itone/app-adapter#oracle_password` | Vault KV v2 |
| `vault-transit:vault:v1:...` | шифртекст в Git, ключ в Vault Transit |
| `ENC(...)` | шифртекст в Git, мастер-пароль в `JASYPT_ENCRYPTOR_PASSWORD` |

`vault-init` при старте инициализирует и распечатывает Vault, включает KV v2
(`secret/`), движок `transit/` с ключом `itone-config`, создаёт сервисный токен
`VAULT_SERVICE_TOKEN` и наполняет секреты `secret/itone/{app-adapter,app-changer,app-dispatcher,publisher,generator,common}`
(см. `vault/init-and-unseal.sh`).

Все значения по умолчанию (токен, пароли) — только для локального контура.

```bash
# зашифровать значение ключом Vault Transit
curl -X POST --data 'my-secret' http://localhost:8888/api/v1/config/encrypt/vault
# зашифровать Jasypt
curl -X POST --data 'my-secret' http://localhost:8888/api/v1/config/encrypt
```

## Локальная разработка без конфиг-сервера

Сервисы запускаются как обычно: клиенты полностью пассивны, если не заданы
`SYS_CONFIG_SERVER_URL` и `SYS_CONFIG_ENABLED`. Используются локальные
`application.yml|properties` и переменные окружения.

## Проверка

```bash
curl -fsS http://localhost:8888/q/health/ready
curl http://localhost:8888/api/v1/config/app-adapter/docker
docker logs config_server
```
