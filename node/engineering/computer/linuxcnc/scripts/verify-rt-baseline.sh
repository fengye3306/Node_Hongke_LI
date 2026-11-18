#!/bin/bash
# 仅编排本案例已批准的实时测量；不修改启动、网卡、CPU/IRQ 或电源配置。
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH

work_dir=$(readlink -f -- "${1:?需要既有构建目录}")
expected_kernel=${2:?需要预期运行内核版本}
case "$work_dir" in
  /home/*/linuxcnc-base-env/*) ;;
  *) printf '拒绝在未批准的目录运行：%s\n' "$work_dir" >&2; exit 1 ;;
esac
test -d "$work_dir"
test "$(stat -c %u "$work_dir")" = "$(id -u)"
test "$(id -u)" -ne 0
test "$(uname -r)" = "$expected_kernel"
test "$(cat /sys/kernel/realtime)" = 1
test -d /sys/devices/system/cpu/cpu7
sudo -n true

for name in linuxcnc axis gmoccapy stepconf pncconf halrun halcmd rtapi_app glxgears cyclictest stress-ng; do
  if pgrep -x "$name" >/dev/null; then
    printf '已有 %s 进程，不能开始独占测量，也不会终止该进程。\n' "$name" >&2
    exit 1
  fi
done
if pgrep -f '(^|/)latency-histogram( |$)' >/dev/null; then
  printf '已有延迟测量进程，不能重复启动。\n' >&2
  exit 1
fi

result_dir=$(mktemp -d "$work_dir/rt-check.XXXXXX")
io_dir="$result_dir/io"
mkdir -- "$io_dir"
hist_pid=
cyclic_pid=
stress_pid=

record() {
  printf '%s %s\n' "$(date --iso-8601=seconds)" "$*" | tee -a "$result_dir/phases.log"
}

monotonic_seconds() {
  # 使用开机单调时间，避免校时改变测试时长。
  local uptime_value unused
  read -r uptime_value unused < /proc/uptime
  printf '%s\n' "${uptime_value%%.*}"
}

capture_hal_data() {
  # 图表只显示到 0.1 us；判定使用未四舍五入的原始 ns。
  local minimum maximum
  minimum=$(/usr/bin/halcmd getp servo.latency-min)
  maximum=$(/usr/bin/halcmd getp servo.latency-max)
  printf '%s %s %s %s\n' "$1" "$(monotonic_seconds)" "$minimum" "$maximum" \
    | tee -a "$result_dir/hal-jitter-ns.txt"
}

foreign_session_present() {
  local name
  for name in linuxcnc axis gmoccapy stepconf pncconf halrun glxgears; do
    if pgrep -x "$name" >/dev/null; then return 0; fi
  done
  return 1
}

cleanup() {
  # 只向本脚本创建的进程发信号，不遍历终止其他会话。
  if [ -n "$stress_pid" ] && kill -0 "$stress_pid" 2>/dev/null; then
    kill -TERM "$stress_pid" 2>/dev/null || true
    wait "$stress_pid" 2>/dev/null || true
  fi
  if [ -n "$hist_pid" ] && kill -0 "$hist_pid" 2>/dev/null; then
    # 标准 latency-histogram 的 SIGINT 处理会清理 HAL；本测试必须独占运行。
    if foreign_session_present; then
      record "发现测试外会话，保留本次延迟工具 PID=$hist_pid，等待人工确认清理"
    else
      kill -INT "$hist_pid" 2>/dev/null || true
      wait "$hist_pid" 2>/dev/null || true
    fi
  fi
  if [ -n "$cyclic_pid" ] && kill -0 "$cyclic_pid" 2>/dev/null; then
    kill -INT "$cyclic_pid" 2>/dev/null || true
    wait "$cyclic_pid" 2>/dev/null || true
  fi
  # 只删除本次新建目录中的固定测试文件，不递归删除目录。
  rm -f -- "$io_dir/io.bin"
  rmdir -- "$io_dir" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

record "开始，内核=$expected_kernel，目录=$result_dir"
record '规约：周期 1000000 ns；最大绝对抖动 100000 ns；最短 1800 s；实际计划约 1860 s'
record 'CPU7 测量；cyclictest FIFO80；--laptop 避免默认修改 PM_QOS；不配置 CPU 隔离或 IRQ'

{
  date --iso-8601=seconds
  uname -a
  cat /proc/sys/kernel/random/boot_id
  cat /sys/kernel/realtime
  ip -br addr
  dpkg-query -W linuxcnc-uspace rt-tests stress-ng
  sha256sum "$0"
} > "$result_dir/environment.txt"

/usr/bin/taskset -c 7 /usr/bin/latency-histogram \
  --nox --nobase --servo 1000000 --sbinsize 1000 --sbins 100 --show --verbose \
  > "$result_dir/linuxcnc-latency.log" 2>&1 &
hist_pid=$!
sleep 5
kill -0 "$hist_pid"
capture_hal_data ready
ps -eLo pid,lwp,cls,rtprio,psr,comm > "$result_dir/threads-ready.txt"
/usr/bin/halcmd show thread > "$result_dir/hal-thread-ready.txt"

# HAL 初始化完成后开始独立的唤醒延迟计数，不在正式测量中重置统计。
started_epoch=$(monotonic_seconds)
sudo -n /usr/bin/cyclictest \
  --affinity=7 --threads=1 --priority=80 --interval=1000 \
  --duration=1860 --mlockall --laptop --histogram=1000 \
  --histfile="$result_dir/cyclic-histogram.txt" \
  --json="$result_dir/cyclic.json" --quiet \
  > "$result_dir/cyclic.log" 2>&1 &
cyclic_pid=$!

record "测量进程已就绪，hist_pid=$hist_pid，cyclic_pid=$cyclic_pid"
record '空闲阶段：300 s'
sleep 300
kill -0 "$cyclic_pid"
kill -0 "$hist_pid"

record '负载阶段：CPU4 worker、内存1 worker/512 MiB，持续1200 s；四次64 MiB直接磁盘读写'
capture_hal_data idle_end
/usr/bin/stress-ng --cpu 4 --vm 1 --vm-bytes 512M --timeout 1200s \
  --metrics-brief > "$result_dir/stress.log" 2>&1 &
stress_pid=$!
for burst in 1 2 3 4; do
  record "磁盘负载开始：第 $burst 次"
  /usr/bin/dd if=/dev/zero of="$io_dir/io.bin" bs=1M count=64 \
    oflag=direct conv=fdatasync status=none
  /usr/bin/dd if="$io_dir/io.bin" of=/dev/null bs=1M iflag=direct status=none
  record "磁盘负载完成：第 $burst 次"
  sleep 300
  kill -0 "$cyclic_pid"
  kill -0 "$hist_pid"
  capture_hal_data "load_$burst"
done
if wait "$stress_pid"; then stress_rc=0; else stress_rc=$?; fi
stress_pid=
record "负载进程已结束，exit=$stress_rc"
test "$stress_rc" -eq 0

remaining=$((started_epoch + 1860 - $(monotonic_seconds)))
record "恢复空闲阶段，剩余约 $remaining s"
if [ "$remaining" -gt 0 ]; then sleep "$remaining"; fi

if wait "$cyclic_pid"; then cyclic_rc=0; else cyclic_rc=$?; fi
cyclic_pid=
record "cyclictest 已结束，exit=$cyclic_rc"
test "$cyclic_rc" -eq 0
capture_hal_data final

# SIGINT 调用标准工具自己的 finish；不直接执行 halrun -U。
# 如果用户在测试期间启动了 glxgears，标准 finish 的 pkill 会影响它，故先拒绝自动结束。
if foreign_session_present; then
  record '发现测试外会话；需人工确认后结束标准延迟工具，不能判通过'
  hist_pid=
  exit 1
fi
kill -INT "$hist_pid"
set +e
wait "$hist_pid"
hist_rc=$?
set -e
hist_pid=
record "LinuxCNC 延迟工具已结束，exit=$hist_rc"
# 本机短测已复现：标准工具走到 Fini 后可返回 1，清理仍会完成。
# 保留真实状态；必须同时验证结束路径、持续数据和 HAL 已清理，不能忽略任意退出 1。
test "$hist_rc" -eq 0 -o "$hist_rc" -eq 1
grep -q 's Fini$' "$result_dir/linuxcnc-latency.log"
hal_clean=0
for cleanup_attempt in 1 2 3 4 5 6 7 8 9 10; do
  sleep 1
  /usr/bin/halcmd -s show thread > "$result_dir/hal-thread-after.txt"
  if ! grep -q 't_servo' "$result_dir/hal-thread-after.txt" \
      && ! pgrep -x rtapi_app >/dev/null; then
    hal_clean=1
    break
  fi
done
test "$hal_clean" -eq 1
record "测量流程完成，实际流程时长=$(( $(monotonic_seconds) - started_epoch )) s；数值验收仍须分析原始日志"
printf '%s\n' "$result_dir"
