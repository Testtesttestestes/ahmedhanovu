#!/usr/bin/env bash
set -euo pipefail

REPORT_AUTHOR="${REPORT_AUTHOR:-Миленькова Ивана}"
ROOT="reports/winter-2026-task7"
LOG_DIR="$ROOT/logs"
IMG_DIR="$ROOT/images"
SRV_DIR="$ROOT/server"
rm -rf "$ROOT"
mkdir -p "$LOG_DIR" "$IMG_DIR" "$SRV_DIR/www"
# shellcheck source=scripts/task_winter_2026_netns_lib.sh
source scripts/task_winter_2026_netns_lib.sh

# Восстановить глобальную настройку журнала даже при ошибке; правила только в netns.
log_all_before=""
cleanup_firewall() {
  local status=$?
  cleanup_netns
  if [[ -n "$log_all_before" ]]; then
    sudo sysctl -q -w "net.netfilter.nf_log_all_netns=$log_all_before" || true
  fi
  return "$status"
}
trap cleanup_firewall EXIT
setup_netns
log_all_before=$(sudo sysctl -n net.netfilter.nf_log_all_netns)
sudo sysctl -q -w net.netfilter.nf_log_all_netns=1
sudo dmesg > "$LOG_DIR/dmesg_before.txt"

# В отличие от run_vm библиотеки, ни одна ошибка конфигурации не подавляется.
apply_vm() {
  printf 'vm$ sudo'
  printf ' %q' "$@"
  printf '\n'
  vm "$@" 2>&1
  echo
}

# --- Сервисы ВМ: SSH (22), HTTP (80), HTTPS (443), а также «лишний» сервис на 3306.
ssh-keygen -q -t ed25519 -N '' -f "$SRV_DIR/ssh_host_ed25519_key" <<<y >/dev/null
sudo mkdir -p /run/sshd
vm /usr/sbin/sshd -D -f /dev/null -p 22 -o ListenAddress="$VM_IP" \
  -o HostKey="$(pwd)/$SRV_DIR/ssh_host_ed25519_key" -o PidFile=none >/dev/null 2>&1 &
echo '<h1>Winter 2026 firewall test page</h1>' > "$SRV_DIR/www/index.html"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$VM_IP" \
  -keyout "$SRV_DIR/key.pem" -out "$SRV_DIR/cert.pem" >/dev/null 2>&1
vm python3 -m http.server 80 --bind "$VM_IP" --directory "$SRV_DIR/www" >/dev/null 2>&1 &
vm python3 - "$VM_IP" "$SRV_DIR" >/dev/null 2>&1 <<'PY' &
import functools, http.server, ssl, sys
ip, d = sys.argv[1], sys.argv[2]
h = functools.partial(http.server.SimpleHTTPRequestHandler, directory=d + '/www')
srv = http.server.HTTPServer((ip, 443), h)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(d + '/cert.pem', d + '/key.pem')
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
PY
vm python3 -c "import socket,time;s=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);s.bind(('$VM_IP',3306));s.listen();time.sleep(600)" >/dev/null 2>&1 &
sleep 2

# --- Построение файервола: каждый echo-request проходит лимит,
# независимо от номера ICMP identifier и состояния conntrack.
{
  echo "# 1. default policies"
  apply_vm iptables -P INPUT DROP
  apply_vm iptables -P FORWARD DROP
  apply_vm iptables -P OUTPUT ACCEPT
  echo "# 2. common logged drop chain"
  apply_vm iptables -N FIREWALL_DROP
  apply_vm iptables -A FIREWALL_DROP -m limit --limit 5/min --limit-burst 20 -j LOG --log-prefix "IPTABLES-DROP: " --log-level 4
  apply_vm iptables -A FIREWALL_DROP -j DROP
  echo "# 3. ICMP echo request chain: accept within limit, otherwise DROP"
  apply_vm iptables -N ICMP_ECHO
  apply_vm iptables -A ICMP_ECHO -m limit --limit 1/second --limit-burst 4 -j ACCEPT
  apply_vm iptables -A ICMP_ECHO -j FIREWALL_DROP
  echo "# 4. loopback and INVALID"
  apply_vm iptables -A INPUT -i lo -j ACCEPT
  apply_vm iptables -A INPUT -m conntrack --ctstate INVALID -j FIREWALL_DROP
  echo "# 5. ICMP must be checked BEFORE the generic ESTABLISHED rule"
  apply_vm iptables -A INPUT -p icmp --icmp-type echo-request -j ICMP_ECHO
  echo "# 6. established and related packets (including echo replies)"
  apply_vm iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  echo "# 7. allow new SSH and HTTP/HTTPS connections"
  apply_vm iptables -A INPUT -p tcp --dport 22 -m conntrack --ctstate NEW -j ACCEPT
  apply_vm iptables -A INPUT -p tcp -m multiport --dports 80,443 -m conntrack --ctstate NEW -j ACCEPT
  echo "# 8. log and drop everything else"
  apply_vm iptables -A INPUT -j FIREWALL_DROP
} > "$LOG_DIR/01_commands.txt"

# Verify exact rules and ordering before testing the traffic.
vm iptables -C INPUT -p icmp --icmp-type echo-request -j ICMP_ECHO
vm iptables -C ICMP_ECHO -m limit --limit 1/second --limit-burst 4 -j ACCEPT
vm iptables -C ICMP_ECHO -j FIREWALL_DROP
vm iptables -C FIREWALL_DROP -j DROP
vm iptables-save > "$ROOT/rules.v4"
python3 - "$ROOT/rules.v4" <<'PY_RULES'
from pathlib import Path
import sys
rules = Path(sys.argv[1]).read_text().splitlines()
inputs = [r for r in rules if r.startswith("-A INPUT ")]
echo = next(i for i, r in enumerate(inputs) if "--icmp-type 8" in r and "-j ICMP_ECHO" in r)
established = next(i for i, r in enumerate(inputs) if "--ctstate RELATED,ESTABLISHED" in r or "--ctstate ESTABLISHED,RELATED" in r)
assert echo < established, "echo-request could bypass the limit via conntrack"
assert inputs[-1] == "-A INPUT -j FIREWALL_DROP"
chain = [r for r in rules if r.startswith("-A ICMP_ECHO ")]
assert len(chain) == 2 and "--limit 1/sec" in chain[0] and "-j ACCEPT" in chain[0] and chain[1] == "-A ICMP_ECHO -j FIREWALL_DROP"
PY_RULES
{
  echo "# save recorded rules (actual command)"
  printf '$ sudo ip netns exec %q iptables-save > %q\n' "$VM_NS" "$ROOT/rules.v4"
  echo
  cat "$ROOT/rules.v4"
} > "$LOG_DIR/02_save.txt"

# Exact counters from the ICMP chain, not inferred from a ping process ID.
icmp_counter() {
  vm iptables -L ICMP_ECHO -n -v -x | awk -v target="$1" '$3 == target {print $1; seen++} END {if (seen != 1) exit 1}'
}

# --- Проверки с «другой машины».
{
  echo "### SSH (22) from $CLIENT_IP"
  echo "client\$ ssh-keyscan -T 3 -t ed25519 $VM_IP"
  client ssh-keyscan -T 3 -t ed25519 "$VM_IP" 2>&1 | grep -v '^#' || true
  echo "client\$ nc -vz -w 3 $VM_IP 22"
  client nc -vz -w 3 "$VM_IP" 22 2>&1 || true
  echo
  echo "### HTTP (80)"
  echo "client\$ curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://$VM_IP/"
  client curl -sS -m 5 -o /dev/null -w '%{http_code}\n' "http://$VM_IP/" 2>&1 || true
  echo "client\$ curl -s http://$VM_IP/"
  client curl -s -m 5 "http://$VM_IP/" 2>&1 || true
  echo
  echo "### HTTPS (443)"
  echo "client\$ curl -k -sS -m 5 -o /dev/null -w '%{http_code}\n' https://$VM_IP/"
  client curl -k -sS -m 5 -o /dev/null -w '%{http_code}\n' "https://$VM_IP/" 2>&1 || true
  echo
  echo "### closed port 3306 (service listens, but firewall drops)"
  echo "client\$ nc -vz -w 3 $VM_IP 3306"
  client nc -vz -w 3 "$VM_IP" 3306 2>&1 || echo "nc: connection timed out (dropped)"
  echo
  # First verify ordinary ping at the intended rate. Then wait for the full bucket.
  echo "### ICMP: normal rate, one process, six packets"
  echo "client\$ ping -n -c 6 -i 1.1 -W 2 $VM_IP"
  slow_accept_before=$(icmp_counter ACCEPT)
  slow_drop_before=$(icmp_counter FIREWALL_DROP)
  client env LC_ALL=C ping -n -c 6 -i 1.1 -W 2 "$VM_IP" | tee "$ROOT/icmp-slow.txt"
  grep -Eq '^6 packets transmitted, 6 received,' "$ROOT/icmp-slow.txt"
  slow_accept_after=$(icmp_counter ACCEPT)
  slow_drop_after=$(icmp_counter FIREWALL_DROP)
  test "$((slow_accept_after - slow_accept_before))" -eq 6
  test "$((slow_drop_after - slow_drop_before))" -eq 0
  echo "ICMP chain counters: accepted +6, dropped +0"
  echo
  echo "# wait for token bucket refill"
  sleep 5
  echo "### ICMP: fast rate, one process and one ICMP identifier, 15 packets"
  echo "client\$ ping -n -c 15 -i 0.1 -W 2 $VM_IP"
  fast_accept_before=$(icmp_counter ACCEPT)
  fast_drop_before=$(icmp_counter FIREWALL_DROP)
  client env LC_ALL=C ping -n -c 15 -i 0.1 -W 2 "$VM_IP" | tee "$ROOT/icmp-fast.txt"
  read -r transmitted received < <(awk '/packets transmitted/ {print $1, $4}' "$ROOT/icmp-fast.txt")
  test "$transmitted" -eq 15
  test "$received" -gt 0
  test "$received" -lt "$transmitted"
  fast_accept_after=$(icmp_counter ACCEPT)
  fast_drop_after=$(icmp_counter FIREWALL_DROP)
  accepted=$((fast_accept_after - fast_accept_before))
  dropped=$((fast_drop_after - fast_drop_before))
  test "$accepted" -eq "$received"
  test "$dropped" -eq "$((transmitted - received))"
  echo "ICMP chain counters: accepted +$accepted, dropped +$dropped"
  echo "PASS: same ping flow is limited; packets cannot bypass via ESTABLISHED."
} > "$LOG_DIR/03_checks.txt"

client nc -z -w 3 "$VM_IP" 22
test "$(client curl -sS -m 5 -o /dev/null -w '%{http_code}' "http://$VM_IP/")" = 200
test "$(client curl -k -sS -m 5 -o /dev/null -w '%{http_code}' "https://$VM_IP/")" = 200
if client nc -z -w 3 "$VM_IP" 3306; then
  echo "ERROR: port 3306 is reachable, firewall is not working" >&2
  exit 1
fi

apply_vm iptables -L -n -v --line-numbers > "$LOG_DIR/04_list.txt"

{
  echo "\$ sudo dmesg | grep IPTABLES-DROP"
  sudo dmesg > "$LOG_DIR/dmesg_after.txt"
  python3 - "$LOG_DIR/dmesg_before.txt" "$LOG_DIR/dmesg_after.txt" "$CLIENT_IP" "$VM_IP" <<'PY_LOG'
from collections import Counter
from pathlib import Path
import sys
before = Counter(Path(sys.argv[1]).read_text(errors="replace").splitlines())
src, dst = sys.argv[3:]
lines = []
for line in Path(sys.argv[2]).read_text(errors="replace").splitlines():
    if before[line]:
        before[line] -= 1
        continue
    if "IPTABLES-DROP:" in line and f"SRC={src} " in line and f"DST={dst} " in line:
        lines.append(line)
for line in lines[-15:]:
    print(line)
assert any("PROTO=ICMP" in line and "TYPE=8" in line for line in lines), "missing excess echo request kernel log"
assert any("DPT=3306" in line for line in lines), "missing blocked TCP port kernel log"
PY_LOG
} > "$LOG_DIR/05_dmesg.txt"
grep -q 'PROTO=ICMP' "$LOG_DIR/05_dmesg.txt"

# Keep the entire raw transcript and split the report images by topic.
mv "$LOG_DIR/03_checks.txt" "$LOG_DIR/03_checks_full.txt"
awk '/^### ICMP: normal rate/{exit} {print}' "$LOG_DIR/03_checks_full.txt" > "$LOG_DIR/03_checks.txt"
awk '/^### ICMP: normal rate/{show=1} show{print}' "$LOG_DIR/03_checks_full.txt" > "$LOG_DIR/03_icmp.txt"

declare -A TITLES=(
  [01_commands]="Последовательность команд файервола"
  [02_save]="Сохранение правил (iptables-save)"
  [03_checks]="Проверка SSH, HTTP/HTTPS, закрытого порта"
  [03_icmp]="Проверка обычного и частого ping одним процессом"
  [04_list]="sudo iptables -L -n -v"
  [05_dmesg]="sudo dmesg | grep IPTABLES-DROP"
)
for name in "${!TITLES[@]}"; do
  python3 scripts/text_to_png.py "$LOG_DIR/$name.txt" "$IMG_DIR/$name.png" --title "${TITLES[$name]}" --font /usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf
done

python3 - "$ROOT/report.json" "$IMG_DIR" "$REPORT_AUTHOR" "$VM_IP" "$CLIENT_IP" <<'PY'
import json, sys
from pathlib import Path
out, img, author, vm, client = sys.argv[1:]
i = lambda n: str(Path(img) / f'{n}.png')
manifest = {
  'title': 'Отчёт по практической работа номер 7 (зима 2026) ' + author,
  'subtitle': 'Построение базового stateful-файервола на iptables.',
  'metadata': [
    {'label': 'ВМ', 'value': f'netns vm, {vm} (sshd :22, HTTP :80, HTTPS :443, тест :3306)'},
    {'label': 'Клиент', 'value': f'netns client, {client}'},
    {'label': 'Политика INPUT', 'value': 'DROP'},
    {'label': 'Открыто', 'value': 'lo, ESTABLISHED/RELATED, 22, 80, 443, ICMP 1/s'},
  ],
  'sections': [
    {'heading': '1. Последовательность команд', 'body': [
      'Политика INPUT установлена в DROP (iptables -P INPUT DROP). Разрешён loopback (-i lo), без которого перестают работать локальные службы.',
      'После loopback и INVALID все входящие ICMP echo-request направляются в ICMP_ECHO до общего разрешения ESTABLISHED/RELATED. Это не позволяет повторным запросам с тем же идентификатором обходить лимит.',
      'Новые TCP-соединения разрешены на порт 22 (SSH) и 80/443 (multiport). Цепочка ICMP_ECHO пропускает один запрос в секунду с начальным запасом до четырёх, остальные направляет в FIREWALL_DROP.',
      'В FIREWALL_DROP пакеты логируются с ограничением частоты и явно отбрасываются. Ни один сверхлимитный echo-request не возвращается к ESTABLISHED/RELATED.'],
     'image': i('01_commands'), 'caption': 'Команды построения файервола.'},
    {'heading': '2. Сохранение правил', 'body': ['Фактически правила сохранены командой sudo ip netns exec vm iptables-save в rules.v4 внутри каталога отчёта. В обычной Debian-ВМ для сохранения при загрузке можно использовать iptables-persistent; на раннере глобальные правила не изменялись.'], 'image': i('02_save'), 'caption': 'Содержимое rules.v4.'},
    {'heading': '3. Вывод iptables -L -n -v', 'body': ['Счётчики pkts/bytes показывают, какие правила сработали во время проверок: пакеты SSH, HTTP, HTTPS и ICMP приняты, остальные залогированы и отброшены политикой.'], 'image': i('04_list'), 'caption': 'Итоговые правила с счётчиками.'},
    {'heading': '4. Проверка доступности SSH и веб-сервера', 'body': [f'С клиента {client}: ssh-keyscan и nc получают SSH-баннер на порту 22, curl возвращает код 200 по HTTP и HTTPS. Порт 3306 слушается службой, но соединение завершается тайм-аутом, так как трафик отбрасывается.'], 'image': i('03_checks'), 'caption': 'Проверки с другой машины.'},
    {'heading': '5. Проверка ограничения ICMP', 'body': ['Обычный ping с интервалом 1,1 секунды должен получить все шесть ответов. Один процесс ping с интервалом 0,1 секунды должен получить лишь часть ответов на 15 запросов. Счётчики ACCEPT и FIREWALL_DROP сверяются с фактическим числом полученных и потерянных пакетов; при расхождении сборка завершается ошибкой.'], 'image': i('03_icmp'), 'caption': 'Фактические результаты двух запусков ping без смены идентификатора.'},
    {'heading': '6. Проверка логов', 'body': ['Команда sudo dmesg | grep IPTABLES-DROP показывает отброшенные пакеты: адрес источника, порт назначения (DPT=3306) и лишние ICMP-запросы сверх лимита.'], 'image': i('05_dmesg'), 'caption': 'Записи IPTABLES-DROP в журнале ядра.'},
  ],
}
Path(out).write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding='utf-8')
PY
python3 scripts/build_pdf_report.py "$ROOT/report.json" "$ROOT/report.pdf"
python3 scripts/append_terminal_transcript.py "$ROOT/report.pdf" "$LOG_DIR/01_commands.txt" "$LOG_DIR/02_save.txt" "$LOG_DIR/03_checks_full.txt" "$LOG_DIR/04_list.txt" "$LOG_DIR/05_dmesg.txt"
echo "Winter 2026 firewall PDF report generated at $ROOT/report.pdf"
