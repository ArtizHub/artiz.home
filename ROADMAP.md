<!--
  - SPDX-FileCopyrightText: 2026 ArtizHub contributors
  - SPDX-License-Identifier: AGPL-3.0-or-later
-->
# План развития комплекса artiz.nodes

Документ описывает развитие связки `artiz.home`, `artiz.lab` и
`artiz.mail-importer`, а также подключение новых приложений. Это внутренний
план ArtizHub, а не часть upstream Nextcloud.

## Состав комплекса

| Репозиторий | Роль |
| --- | --- |
| `artiz.home` | Форк Nextcloud Server 36 с персональной конфигурацией, Compose-стеком и приложениями |
| `artiz.lab` | Парсер PDF лабораторных отчётов: standalone Streamlit и stateless HTTP-worker |
| `artiz.mail-importer` | Приложение `mail_importer`: импорт PDF-вложений из IMAP в файлы пользователя |
| `artiz.lab-results` | Приложение `lab_results`: разбор PDF, сопоставление параметров и графики (выносится из `artiz.home`) |

## Принятые решения

- **1A–1D.** Развиваются все четыре направления: эксплуатация и надёжность,
  функциональность `lab_results`, функциональность `mail_importer`,
  инженерная база (CI, тесты, релизы).
- **2C.** Целевой сценарий — доступ из интернета для узкого круга
  пользователей. Поэтому безопасность и восстановление после сбоев
  приоритетнее новой функциональности.
- **3B.** `lab_results` выносится в отдельный репозиторий ArtizHub
  (`artiz.lab-results`) и подключается к `artiz.home` git-подмодулем.
  `mail_importer` и `artiz.lab` остаются отдельными репозиториями.
- **4D.** Сначала OCR для сканированных PDF, затем опциональное
  LLM-извлечение поверх распознанного текста.

## Как ведётся план

- Чеклист ниже — источник истины. Статус шага меняется в том же коммите или
  PR, который завершает работу.
- Выполненный шаг отмечается `[x]` со ссылкой на коммит, PR или тег.
- Новые шаги добавляются в конец соответствующего раздела с кратким
  обоснованием.
- Порядок шагов отражает зависимости: безопасность и восстановление данных
  раньше функциональности.

## Чеклист

### Зафиксировать текущее состояние

- [x] `mail_importer`: закоммитить накопленную работу логическими коммитами,
      проверить миграции на чистой БД и тесты.
      Коммиты `5d71b53`, `9be1dd7`, `2c1444d`, `8958c61`; 16 тестов проходят,
      схема `oc_mail_importer_mailboxes` содержит `last_imported_count`,
      `last_import_count_known`, `failed_runs`.

### Архитектура приложений

- [x] `lab_results`: вынести `apps/lab_results` в репозиторий
      `artiz.lab-results` с сохранением истории, добавить README, лицензию и
      phpunit-конфиг, подключить git-подмодулем; обновить `.gitmodules`,
      `.gitignore`, `artiz-home.sh`, `entrypoint.sh`, `compose.personal.yaml`
      и `PERSONAL_CLOUD.md`; проверить сборку образа, включение приложения и
      миграции.
      Репозиторий <https://github.com/ArtizHub/artiz.lab-results>, подмодуль
      зафиксирован на коммите `6d6da1a`.

### Безопасность и публикация

- [x] TLS-терминация: reverse proxy в Compose с автоматическим сертификатом,
      `overwritehost`, `overwriteprotocol=https`, `forwarded_for_headers`,
      HSTS и `trusted_domains`; прямой порт только на loopback.
      Caddy в профиле `tls`, команда `./artiz-home.sh up-tls`; проверено на
      изолированном стеке с локальным CA: HTTPS, HSTS и редирект с HTTP.
- [x] Закрыть публичную регистрацию: `admin_approval_required`, allowlist
      доменов email, обязательная верификация; настроить SMTP и проверить
      доставку писем.
      Настройки применяются в `entrypoint.sh`, SMTP задаётся переменными
      `ARTIZ_SMTP_*`, проверка доставки — `./artiz-home.sh mail-test`.
      Фактическая доставка требует реального SMTP-сервера и проверяется
      вручную после заполнения `.env.personal`.
- [x] Аутентификация `lab-parser` общим секретом из env: проверка
      Bearer-токена в `worker.py` (healthcheck без токена) и передача токена
      из `LabResultsService`.
      `ARTIZ_LAB_TOKEN` в парсере, `ARTIZ_LAB_PARSER_TOKEN` в Compose;
      парсер не стартует без секрета, `/health` открыт.
- [x] Hardening Nextcloud: 2FA для администратора, `session_lifetime`,
      bruteforce, `lost_password_link=disabled`, проверка
      `occ security:routes`; убрать принудительный `--force` для
      `registration` и `admincockpit` либо задокументировать риск.
      `occ security:routes` в этой версии отсутствует — используется
      `occ setupchecks`. Настройки применяются в `entrypoint.sh`, отсутствие
      2FA выводит предупреждение, `--force` сохранён и задокументирован.

### Эксплуатация

- [x] `artiz-home.sh backup` и `restore`: `pg_dump`, volumes `config`/`data`,
      `.env.personal`, ротация и проверка целостности; тестовое
      восстановление в отдельный compose-проект.
      `backup`/`restore`/`restore-verify` в `artiz-home.sh` (`c6bb3268`):
      дамп `pg_dump --no-owner --no-privileges`, архив обоих volumes,
      `database.env` с параметрами подключения из `config.php`, `SHA256SUMS`,
      ротация по `ARTIZ_BACKUP_KEEP`. Проверено: бэкап 423 МБ, полное
      восстановление на живом стеке (127 таблиц, 3 пользователя, HTTP 200),
      `restore-verify` в отдельные volumes, отказ на повреждённом архиве и на
      несовпадении контрольных сумм, ротация до двух архивов. Роль приложения
      `oc_admin` пересоздаётся при восстановлении, поэтому дамп снимается без
      владельцев и привилегий.
- [x] Healthcheck для `nextcloud-pg` и `cron`, команда `artiz-home.sh doctor`
      (версии, диск, права, cron, последние ошибки) и базовые алерты.
      `doctor` добавлен ранее (`0a477a3c`); в этом шаге — healthcheck обоих
      контейнеров: проба `status.php` для веба (200 и 503 считаются живыми,
      чтобы обновление не помечало контейнер больным) и heartbeat
      `/tmp/artiz-home-cron-heartbeat` с порогом 20 минут для cron. `doctor`
      завершается разделом `alerts` и кодом 1 при проблемах (сервис не
      запущен, unhealthy, перезапускающийся контейнер, устаревший heartbeat,
      диск ≥ 90%), `--notify` отправляет алерты на `ARTIZ_ALERT_EMAIL` через
      настроенный SMTP.
- [x] Зафиксировать digest образов, описать обновление с `maintenance:mode`,
      `occ upgrade` и откатом; проверить процедуру на копии данных.
      Базовые образы закреплены по digest: `php`/`composer` в
      `Dockerfile.personal` через `ARG`, `postgres`/`caddy`/`python` и
      вспомогательный `alpine` — через переменные Compose и скрипта. Команда
      `./artiz-home.sh upgrade` делает бэкап, сохраняет текущий режим
      публикации, входит в maintenance mode, пересобирает образы, пересоздаёт
      контейнеры, выходит из maintenance mode, выполняет `occ upgrade` и ждёт
      готовности `status.php`. Проверено на живом стеке: полный цикл завершается
      успешно, привязка `192.168.0.103:80` сохраняется, `doctor` не находит
      ошибок кроме заполненного диска хоста; бэкап обновления проходит
      `restore-verify` (127 таблиц, 3 пользователя, 669 файлов). Откат
      описан в `PERSONAL_CLOUD.md`: `git checkout`, `restore`, `up`.

### Инженерная база

- [x] CI для `artiz.mail-importer`: php lint, php-cs-fixer, PHPUnit на
      Nextcloud-образе, REUSE.
      Тесты переведены на пакет `nextcloud/ocp` (стабы публичного API),
      поэтому полный checkout Nextcloud не нужен: `composer install` и
      `vendor/bin/phpunit` достаточно. Workflow `.github/workflows/ci.yml`
      содержит четыре job: php lint, php-cs-fixer через
      `nextcloud/coding-standard`, PHPUnit на PHP 8.3 и 8.4, REUSE.
      Локально проверено: 16 тестов, 44 assertions на 8.3 и 8.4, стиль без
      замечаний, REUSE 39/39. Попутно исправлен `MailboxStatusWidgetTest`:
      `willReturnMap` не срабатывал, потому что PHPUnit подставляет
      дефолтные аргументы мока перед сопоставлением.
- [x] CI для `artiz.lab`: ruff, unittest, сборка `Dockerfile.worker`,
      smoke-тесты `/health` и `/parse` на фикстуре PDF.
      `.github/workflows/ci.yml`: ruff по правилам из `pyproject.toml`, 55
      тестов на Python 3.12, сборка `Dockerfile.worker` и smoke-проверки
      контракта (`/health` без секрета, `401` без Bearer, измерения с
      токеном, отказ старта без `ARTIZ_LAB_TOKEN`), REUSE. PDF для smoke-теста
      генерирует `scripts/sample_pdf.py`, потому что тесты строят фикстуры
      в памяти и не являются импортируемым пакетом. Локально проверено:
      ruff чист, 55 тестов проходят, образ собирается, все четыре
      smoke-проверки дают ожидаемый результат, REUSE 20/20.
- [x] Тесты `artiz.lab-results`: интеграционные тесты API и
      `LabResultsService` на реальной БД, vitest для чистых функций
      `charts.js`.
      `LabResultsServiceIntegrationTest` (группа `DB`) проверяет разбор,
      повторный импорт, алиасы, исключения, графики и изоляцию пользователей
      на реальной БД; `ApiControllerTest` — коды ответов и передачу
      параметров. Чистые функции вынесены в `js/charts-utils.js`, который
      загружается перед `charts.js`; для него 27 vitest-тестов. Проверено:
      46 PHPUnit-тестов (187 assertions) на sqlite и PostgreSQL, 27
      vitest-тестов; коммит `68e1cde`.
- [ ] CI для `artiz.lab-results`: php lint, php-cs-fixer, PHPUnit на образе
      Nextcloud, vitest, REUSE и smoke-сборка `artiz.home` с подмодулями.
- [ ] Релизы: semver и CHANGELOG для `artiz.lab-results`, `mail_importer` и
      `artiz.lab`; синхронизация версии `info.xml` с git-тегом, tarball и
      обновление gitlink подмодуля в `artiz.home` по тегу.

### Функциональность lab_results

- [ ] Фоновая задача авторазбора новых и изменённых PDF по etag/mtime с
      очередью, прогрессом в UI и уведомлением.
- [ ] Нормализация единиц с сохранением исходных значений, отображение
      референсного диапазона и флагов H/L на графиках.
- [ ] Экспорт измерений в CSV/JSON, экспорт графика в PNG/SVG и
      API-эндпоинт экспорта.
- [ ] UX: выбор папки через file picker, поиск и сортировка метрик,
      объединение дублей, редактирование и удаление алиасов, массовые
      операции.
- [ ] Локализация: вынести русские строки в `l10n/ru.json` и `en.json`,
      перевести PHP-шаблоны и JS на `t()`/`@nextcloud/l10n`.
- [ ] Устойчивость парсера: retry и таймауты, кэш результатов по etag, лимит
      параллельных запросов и корректная обработка недоступности
      `lab-parser`.

### Функциональность mail_importer

- [ ] Правила фильтрации по отправителю, теме и типу вложения,
      переименование по шаблону и дедупликация по хэшу содержимого.
- [ ] OAuth2/XOAUTH2 для Gmail и Outlook с сохранением токенов через
      `ICrypto` и проверкой TLS.
- [ ] Уведомления об ошибках и успешных импортах, метрики производительности
      в dashboard-виджете.

### OCR и LLM

- [ ] OCR: `tesseract-ocr` с русским языком и рендеринг страниц в
      `Dockerfile.worker`; в `parser.py` использовать OCR как fallback при
      отсутствии текстового слоя с сохранением confidence и признака
      источника.
- [ ] OCR: признак источника извлечения и confidence в схеме `lab_results`,
      отображение в UI с ручным подтверждением результатов.
- [ ] LLM: опциональное извлечение через локальную модель с валидацией по
      строгой JSON-схеме, флагом в настройках, аудитом запросов и тестами на
      фикстурах.

### Документация

- [ ] Обновить `PERSONAL_CLOUD.md` и README: TLS, регистрация,
      бэкап/восстановление, обновления, разработка `lab_results` в отдельном
      репозитории; добавить чеклист подключения нового приложения.

## Известные ограничения

- `docker/personal/Caddyfile` использует глобальную опцию `email`, которая
  требует непустого значения: при пустом `ARTIZ_HOME_ACME_EMAIL` контейнер
  `proxy` перезапускается с ошибкой разбора конфигурации. `./artiz-home.sh
  up-tls` такую конфигурацию не допускает, но прямой
  `docker compose --profile tls up` — допускает.
- Полный диск на хосте переводит диск Docker VM в режим только для чтения:
  PostgreSQL отвечает `could not open file ...: Read-only file system`, а
  демон отказывается писать метаданные. Лечится освобождением места и
  перезапуском Docker Desktop; `docker builder prune -af` освободил 14,8 ГБ.
  Перед запуском `backup` стоит проверять свободное место — архив занимает
  около 420 МБ на текущем объёме данных.
