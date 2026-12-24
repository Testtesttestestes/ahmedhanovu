# Автоматические отчёты по заданиям (GitHub Actions)

В репозитории настроены **9 отдельных workflow** (по одному на каждую практическую работу):

1. `Task 1 - VM and Linux install report`
2. `Task 2 - Terminal commands report`
3. `Task 3 - Filesystem image report`
4. `Task 4 - SSH and RDP remote access report`
5. `Task 5 - Users, permissions and sudo report`
6. `Task 6 - Crontab backup report`
7. `Task 7 - Process signals report`
8. `Task 8 - Journalctl report`
9. `Task 9 - Environment variables report`

Каждый workflow:
- запускается вручную (`workflow_dispatch`),
- выполняет набор команд для практической работы,
- формирует PNG-иллюстрации по выводу команд,
- собирает **красиво оформленный PDF-отчёт** с заголовком вида `Отчёт по практической работа номер {номер работы} Миленькова Ивана`,
- выгружает в артефакты **только `report.pdf`**, а не весь каталог с промежуточными файлами.

Имя автора задаётся прямо в workflow через переменную `REPORT_AUTHOR`, поэтому его можно легко заменить без редактирования shell-скриптов.

> Для задания 1 используется подход с cloud image + cloud-init (пользователь задаётся переменной `SURNAME`, по умолчанию `Milenkov`) и формируется команда запуска VM в QEMU.

## Зима 2026: sed и awk

- [Практическая работа 4 — PDF](winter2026/Winter2026-Task4-Report.pdf), [полная команда sed](winter2026/Task4-commands.txt).
- [Практическая работа 5 — PDF](winter2026/Winter2026-Task5-Report.pdf), [полные команды awk и результаты](winter2026/Task5-commands.txt).

В отчётах сохранены обычные изображения терминала и добавлены страницы с копируемым текстом команд, без сокращений. Команды печатаются из тех же аргументов, с которыми они выполняются.

## Зима 2026: iptables

- `Winter 2026 Task 6 - iptables basics report` (`scripts/task_winter_2026_iptables_basics_report.sh`): просмотр правил и таблиц, резервная копия `iptables-save`, очистка с политикой ACCEPT, блокировка ping с определённого IP, проверка с другой машины и удаление правила по номеру строки.
- `Winter 2026 Task 7 - iptables firewall report` (`scripts/task_winter_2026_firewall_report.sh`): политика DROP, loopback, ESTABLISHED/RELATED, SSH, HTTP/HTTPS, ICMP с лимитом, логирование `IPTABLES-DROP` и сохранение правил. Начиная с исправленной версии, каждый echo-request проходит отдельную цепочку ICMP_ECHO до общего ESTABLISHED/RELATED. Сверхлимитные запросы идут в LOG/DROP. Проверяется один обычный процесс ping и один учащённый процесс ping, а результаты сверяются со счётчиками правил. Затем проверяются SSH и веб-сервер, выводятся `iptables -L -n -v` и `dmesg | grep IPTABLES-DROP`.

[Отчёт задания 7 после исправления](winter2026/Winter2026-Task7-Report.pdf), [проверенный запуск CI](https://github.com/Testtesttestestes/ahmedhanovu/actions/runs/51594742364): обычный ping 6/6, частый ping одним процессом 5/15 (10 пакетов отброшены). Счётчики цепочки совпали с результатом ping, SSH/HTTP/HTTPS доступны, порт 3306 заблокирован.

«ВМ» и «другая машина» здесь — два сетевых пространства имён (`netns vm` 10.200.0.1 и `netns client` 10.200.0.2), соединённые veth-парой (`scripts/task_winter_2026_netns_lib.sh`). Правила iptables применяются только внутри `netns vm`, сеть раннера не затрагивается.

## Зима 2026: Docker и RAID

- `Winter 2026 Task 8 - Docker nginx report` (`scripts/task_winter_2026_docker_nginx_report.sh`): Docker, `docker pull nginx`, запуск с `-p 8080:80`, проверка `docker ps` и `curl`, создание `index.html` с именем через `docker exec`, перезапуск контейнера и кастомная страница.
- `Winter 2026 Task 9 - mdadm RAID 1 and RAID 5 report` (`scripts/task_winter_2026_raid_report.sh`): RAID 1 `/dev/md0` из двух дисков и RAID 5 `/dev/md1` из трёх, `/proc/mdstat` во время синхронизации, `mdadm --detail`, ext4, монтирование и проверка файлов, в том числе при отказе одного диска. Диски — loop-устройства поверх файлов.

## Зима 2026: восстановление Linux

- [Задание 10 — диагностика и восстановление Linux](winter2026/task10-linux-recovery.md): пять практических сценариев в одноразовой ВМ. [Отчёт повторного прогона 24.12.2026 (PDF)](winter2026/Winter2026-Task10-Report.pdf), [полные журналы команд и вывода](winter2026/task10-transcripts/). Все пять сценариев выполнены на самостоятельных QCOW2-копиях Debian 12 в QEMU без GitHub Actions; неудачные попытки тоже сохранены. Пароли в отчёт не включены.
