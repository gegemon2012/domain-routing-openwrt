#!/bin/sh

# --- Шаг 1: Установка пакетов (irqbalance, zram) ---
echo -e "\n--- Шаг 1: Установка пакетов ---"
echo "Нажмите ЛЮБУЮ клавишу за 15 сек, чтобы ПРОПУСТИТЬ установку пакетов."
if read -t 15 -n 1 < /dev/tty; then
    echo -e "\n[!] Установка пропущена."
else
    echo -e "\n[+] Обновление репозиториев и установка..."
    opkg update
    opkg install irqbalance luci-app-irqbalance zram-swap kmod-zram
fi

# --- Шаг 2: Тонкая настройка системы ---
echo -e "\n--- Шаг 2: Оптимизация системы ---"

# Настройка IRQ (распределение нагрузки на ядра)
if [ -f /etc/config/irqbalance ]; then
    uci set irqbalance.irqbalance.enabled='1'
    uci commit irqbalance
    /etc/init.d/irqbalance enable
    /etc/init.d/irqbalance start
fi

# Настройка ZRAM (50% RAM, lzo для скорости)
TOTAL_RAM=$(grep MemTotal /proc/meminfo | awk '{print $2}')
ZRAM_MB=$(( TOTAL_RAM / 2048 ))
[ "$ZRAM_MB" -gt 2048 ] && ZRAM_MB=2048
uci set system.@system[0].zram_size_mb="$ZRAM_MB"
uci set system.@system[0].zram_comp_algo="lzo"

# Настройка Watchdog
uci set system.@system[0].watchdog_period='50'
uci set system.@system[0].watchdog_timeout='300'
uci commit system

# --- Шаг 3: Hardware Flow Offloading ---
echo -e "\n--- Шаг 3: Аппаратное ускорение (Flow Offloading) ---"
# Включаем программное и аппаратное ускорение трафика
uci set firewall.@defaults[0].flow_offloading='1'
uci set firewall.@defaults[0].flow_offloading_hw='1'
uci commit firewall
/etc/init.d/firewall restart

/etc/init.d/zram restart
echo "✅ Оптимизация завершена! Проверьте статус в LuCI (Firewall -> Routing)."
