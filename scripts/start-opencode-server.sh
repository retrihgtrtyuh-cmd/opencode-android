#!/data/data/com.termux/files/usr/bin/bash
# Arranca (o para) el servidor OpenCode dentro del proot que ya existe en
# Termux, preparado para que lo llame OpenCode Android con RUN_COMMAND.
#
# Uso desde OpenCode Android:
#   start-opencode-server.sh <puerto> <contrasena>   -> arranca/idempotente
#   start-opencode-server.sh stop <puerto>           -> para el servidor
#
# Uso manual en Termux:
#   chmod +x ~/.termux/tasker/start-opencode-server.sh
#   ~/.termux/tasker/start-opencode-server.sh 4099 'mi-contrasena'
#
# Opcional: ~/.termux/tasker/opencode-env.sh (chmod 600) con variables como:
#   ROUTERAI_API_KEY=sk-...
#   # OPENCODE_PROOT_ROOTFS=$HOME/ubuntu
#   # OPENCODE_PROOT_HOME=/root
#   # OPENCODE_WORKDIR=/workspace
#   # OPENCODE_MODELS_PATH=/ruta/dentro/del/proot/models.json
#   # EXTRA_BINDS="/sdcard/no-code-project:/projects /sdcard/otra:/otra"
#
# El catalogo models.json con RouterAI se toma de models-routerai.catalog
# (o models.json.gz / models.json) junto a este script, o de
# ~/.config/opencode-android/. Si OPENCODE_MODELS_PATH ya viene definido en
# el entorno, se respeta ese valor.
set -u
umask 077

HOME="${HOME:-/data/data/com.termux/files/home}"
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
TASKER_DIR="$HOME/.termux/tasker"
SCRIPT_DIR="$(cd "$(dirname "$0")" 2>/dev/null && pwd || echo "$TASKER_DIR")"
mkdir -p "$TASKER_DIR" 2>/dev/null || true

# Variables opcionales del usuario (RouterAI, rootfs, binds, etc.).
for conf in "$TASKER_DIR/opencode-env.sh" "$SCRIPT_DIR/opencode-env.sh" \
        "$HOME/.config/opencode-android/env.sh"; do
    if [ -f "$conf" ]; then
        # shellcheck disable=SC1090
        . "$conf"
    fi
done

MODE="start"
PORT="${OPENCODE_PORT:-4099}"
PASS=""
if [ "${1:-}" = "stop" ]; then
    MODE="stop"
    [ -n "${2:-}" ] && PORT="$2"
else
    if [ -n "${1:-}" ]; then PORT="$1"; fi
    if [ -n "${2:-}" ]; then PASS="$2"; fi
fi
case "$PORT" in
    ''|*[!0-9]*) PORT=4099 ;;
esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then PORT=4099; fi
if [ -z "$PASS" ]; then
    PASS="${OPENCODE_PASSWORD:-${OPENCODE_SERVER_PASSWORD:-}}"
fi

LOG="$TASKER_DIR/opencode-server-$PORT.log"
OC_TMP="$TASKER_DIR/tmp"
mkdir -p "$OC_TMP" 2>/dev/null || true
HOST_PIDFILE="$TASKER_DIR/opencode-server-$PORT.proot.pid"
INNER_PIDFILE="$OC_TMP/opencode-server-$PORT.pid"
LOCKDIR="$TASKER_DIR/.opencode-start-$PORT.lock"

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '?')" "$*" >> "$LOG" 2>/dev/null || true
    printf '%s\n' "$*" >&2
}

health_alive() {
    if command -v curl >/dev/null 2>&1; then
        local code
        code="$(curl -s -m 2 -o /dev/null -w '%{http_code}' \
            "http://127.0.0.1:$PORT/api/info" 2>/dev/null || true)"
        if [ "$code" = "200" ] || [ "$code" = "401" ]; then
            return 0
        fi
    fi
    if command -v nc >/dev/null 2>&1; then
        nc -z -w 1 127.0.0.1 "$PORT" >/dev/null 2>&1 && return 0
    fi
    if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then
        return 0
    fi
    return 1
}

pid_alive() {
    local f="$1" p
    [ -f "$f" ] || return 1
    p="$(cat "$f" 2>/dev/null | tr -cd '0-9')"
    [ -n "$p" ] || return 1
    kill -0 "$p" 2>/dev/null
}

stop_server() {
    local f p
    for f in "$HOST_PIDFILE" "$INNER_PIDFILE"; do
        if [ -f "$f" ]; then
            p="$(cat "$f" 2>/dev/null | tr -cd '0-9')"
            if [ -n "$p" ]; then
                kill -TERM "$p" 2>/dev/null || true
            fi
        fi
    done
    # Por si el servidor lo arranco otro script/terminal sin pidfile.
    if command -v pkill >/dev/null 2>&1; then
        pkill -TERM -f "opencode serve --hostname 127.0.0.1 --port $PORT" 2>/dev/null || true
    fi
    sleep 1
    for f in "$HOST_PIDFILE" "$INNER_PIDFILE"; do
        if [ -f "$f" ]; then
            p="$(cat "$f" 2>/dev/null | tr -cd '0-9')"
            if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
                kill -KILL "$p" 2>/dev/null || true
            fi
            rm -f "$f" 2>/dev/null || true
        fi
    done
    log "servidor del puerto $PORT detenido"
}

if [ "$MODE" = "stop" ]; then
    stop_server
    exit 0
fi

if health_alive; then
    log "el servidor ya responde en 127.0.0.1:$PORT"
    exit 0
fi

# Evita dos arranques simultaneos si la app reenvia RUN_COMMAND.
if ! mkdir "$LOCKDIR" 2>/dev/null; then
    for _ in $(seq 1 30); do
        if health_alive; then
            log "el servidor ya responde (esperando el candado)"
            exit 0
        fi
        if [ -f "$LOCKDIR/pid" ]; then
            lp="$(cat "$LOCKDIR/pid" 2>/dev/null | tr -cd '0-9')"
            if [ -n "$lp" ] && ! kill -0 "$lp" 2>/dev/null; then
                rm -rf "$LOCKDIR" 2>/dev/null || true
                mkdir "$LOCKDIR" 2>/dev/null || true
                break
            fi
        fi
        sleep 1
    done
    rm -rf "$LOCKDIR" 2>/dev/null || true
    mkdir "$LOCKDIR" 2>/dev/null || true
fi
echo $$ > "$LOCKDIR/pid" 2>/dev/null || true
trap 'rm -rf "$LOCKDIR" 2>/dev/null || true' EXIT

# Si ya hay un arranque vivo (p. ej. la app reenvio RUN_COMMAND mientras
# opencode tardaba en arrancar), no lanzar un segundo proot.
if pid_alive "$HOST_PIDFILE" || pid_alive "$INNER_PIDFILE"; then
    log "ya hay un arranque/servidor en curso en el puerto $PORT"
    exit 0
fi

# --- Detectar el proot existente -------------------------------------------
expand_home() {
    case "$1" in
        "~"/*) printf '%s/%s\n' "$HOME" "${1#\~/}" ;;
        "~") printf '%s\n' "$HOME" ;;
        '$HOME'/*) printf '%s/%s\n' "$HOME" "${1#\$HOME/}" ;;
        '$PREFIX'/*) printf '%s/%s\n' "$PREFIX" "${1#\$PREFIX/}" ;;
        /*) printf '%s\n' "$1" ;;
        *) printf '%s/%s\n' "$HOME" "$1" ;;
    esac
}

looks_like_rootfs() {
    [ -d "$1" ] || return 1
    local d h
    d="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
    h="$(cd "$HOME" 2>/dev/null && pwd -P)" || h="$HOME"
    [ "$d" = "$h" ] && return 1
    [ -d "$d/etc" ] || [ -d "$d/usr" ] || [ -d "$d/bin" ] || [ -d "$d/root" ]
}

shortcut_proot_lines() {
    local f
    for f in "$HOME"/.shortcuts/* "$HOME"/.shortcuts/.* \
            "$HOME"/.termux/tasker/*.sh; do
        [ -f "$f" ] || continue
        case "$f" in
            *.bak|*.bak.*|*~|*/start-opencode-server.sh) continue ;;
        esac
        [ "$f" = "$0" ] && continue
        awk '
            { line = $0
              if (sub(/\\[[:space:]]*$/, "", line)) { buf = buf line " "; next }
              print buf line; buf = ""
            }
            END { if (buf != "") print buf }
        ' "$f" 2>/dev/null \
            | grep -E '(^|[[:space:]/])(proot|proot-distro)([[:space:]]|$)' 2>/dev/null || true
    done
}

detect_rootfs() {
    local rf line name
    if [ -n "${OPENCODE_PROOT_ROOTFS:-}" ]; then
        rf="$(expand_home "$OPENCODE_PROOT_ROOTFS")"
        if looks_like_rootfs "$rf"; then printf '%s\n' "$rf"; return 0; fi
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        rf="$(printf '%s\n' "$line" | sed -nE \
            's/.*(--rootfs[= ]|-r[= ])([^ ]+).*/\2/p' | head -n1 | tr -d "\"'")"
        if [ -n "$rf" ]; then
            rf="$(expand_home "$rf")"
            # --rootfs=. solo es valido si se resuelve dentro del propio
            # contenedor; expand_home lo convertiria en $HOME y no es un rootfs.
            if looks_like_rootfs "$rf"; then printf '%s\n' "$rf"; return 0; fi
        fi
        name="$(printf '%s\n' "$line" | sed -nE \
            's/.*proot-distro[[:space:]]+login[[:space:]]+([^[:space:]]+).*/\1/p' \
            | head -n1 | tr -d "\"'")"
        if [ -n "$name" ]; then
            for rf in "$PREFIX/var/lib/proot-distro/installed-rootfs/$name" \
                    "$PREFIX/var/lib/proot-distro/containers/$name/rootfs"; do
                if looks_like_rootfs "$rf"; then printf '%s\n' "$rf"; return 0; fi
            done
        fi
    done < <(shortcut_proot_lines)

    for rf in "$PREFIX"/var/lib/proot-distro/installed-rootfs/*; do
        if looks_like_rootfs "$rf"; then
            printf '%s\n' "$rf"; return 0
        fi
    done
    for rf in "$PREFIX"/var/lib/proot-distro/containers/*/rootfs; do
        if looks_like_rootfs "$rf"; then
            printf '%s\n' "$rf"; return 0
        fi
    done
    for rf in "$HOME/ubuntu" "$HOME/debian" "$HOME/alpine" "$HOME/arch" \
            "$HOME/rootfs" "$HOME/proot" "$HOME/.proot" "$HOME/ubuntu-fs" \
            "$HOME/debian-fs" "$HOME/alpine-fs" "$HOME/linuxdistro" \
            "$HOME/.local/share/proot" "$HOME/ubuntu24" "$HOME/kali-arm64"; do
        if looks_like_rootfs "$rf"; then
            printf '%s\n' "$rf"; return 0
        fi
    done
    for osrel in "$HOME"/*/etc/os-release "$HOME"/*/*/etc/os-release; do
        if [ -f "$osrel" ]; then
            local d
            d="$(dirname "$(dirname "$osrel")")"
            if looks_like_rootfs "$d"; then printf '%s\n' "$d"; return 0; fi
        fi
    done
    return 1
}

declare -a BINDS=()
declare -a BIND_DESTS=()
add_bind() {
    local spec="$1" src="${1%%:*}" dst="${1#*:}" d
    [ "$spec" != "$src" ] || return 0
    [ -e "$src" ] || return 0
    for d in "${BIND_DESTS[@]:-}"; do
        [ "$d" = "$dst" ] && return 0
    done
    BINDS+=("$spec")
    BIND_DESTS+=("$dst")
}

# Reutiliza las --bind del proot que ya usa el usuario (p.ej. VibeCode.sh).
while IFS= read -r line; do
    [ -n "$line" ] || continue
    while IFS= read -r token; do
        [ -n "$token" ] || continue
        token="$(printf '%s' "$token" | tr -d "\"'")"
        case "$token" in
            --bind=*) token="${token#--bind=}" ;;
            --bind\ *) token="${token#--bind }" ;;
            -b=*) token="${token#-b=}" ;;
            -b\ *) token="${token#-b }" ;;
        esac
        case "$token" in
            *:*)
                src="${token%%:*}"
                dst="${token#*:}"
                add_bind "$(expand_home "$src"):$dst"
                ;;
        esac
    done < <(printf '%s\n' "$line" | grep -oE -- '(--bind|-b)[= ][^[:space:]]+' 2>/dev/null || true)
done < <(shortcut_proot_lines)

# Enlaces basicos y proyectos visibles dentro del proot.
add_bind "/dev:/dev"
add_bind "/proc:/proc"
add_bind "/sys:/sys"
add_bind "/dev/urandom:/dev/random"
# proot-distro usa sysdata para /proc y /sys que Android no deja leer tal cual.
CONTAINER_DIR="$(dirname "$(detect_rootfs || echo /nonexistent/rootfs)")"
if [ -d "$CONTAINER_DIR/sysdata" ]; then
    add_bind "$CONTAINER_DIR/sysdata/sys_empty:/sys/fs/selinux"
    add_bind "$CONTAINER_DIR/sysdata/loadavg:/proc/loadavg"
    add_bind "$CONTAINER_DIR/sysdata/stat:/proc/stat"
    add_bind "$CONTAINER_DIR/sysdata/uptime:/proc/uptime"
    add_bind "$CONTAINER_DIR/sysdata/version:/proc/version"
    add_bind "$CONTAINER_DIR/sysdata/vmstat:/proc/vmstat"
    add_bind "$CONTAINER_DIR/sysdata/sysctl_entry_cap_last_cap:/proc/sys/kernel/cap_last_cap"
    add_bind "$CONTAINER_DIR/sysdata/sysctl_inotify_max_user_watches:/proc/sys/fs/inotify/max_user_watches"
    add_bind "$CONTAINER_DIR/sysdata/sysctl_kernel_overflowuid:/proc/sys/kernel/overflowuid"
    add_bind "$CONTAINER_DIR/sysdata/sysctl_kernel_overflowgid:/proc/sys/kernel/overflowgid"
fi
if [ -d "$CONTAINER_DIR/shm" ]; then
    add_bind "$CONTAINER_DIR/shm:/dev/shm"
fi
if [ -d /storage/emulated/0 ]; then
    add_bind "/storage/emulated/0:/sdcard"
    add_bind "/storage/emulated/0/no-code-project:/projects"
elif [ -d /sdcard ]; then
    add_bind "/sdcard:/sdcard"
    add_bind "/sdcard/no-code-project:/projects"
fi
if [ -d "$HOME/no-code-project" ]; then
    add_bind "$HOME/no-code-project:/projects"
fi
if [ -n "${EXTRA_BINDS:-}" ]; then
    for spec in $EXTRA_BINDS; do
        add_bind "$spec"
    done
fi
add_bind "$OC_TMP:/tmp"

ROOTFS="$(detect_rootfs || true)"
if [ -z "$ROOTFS" ]; then
    log "ERROR: no se encontro rootfs de proot. Define OPENCODE_PROOT_ROOTFS en $TASKER_DIR/opencode-env.sh (p. ej. export OPENCODE_PROOT_ROOTFS=\$HOME/ubuntu)."
    exit 42
fi
log "usando proot rootfs=$ROOTFS puerto=$PORT"

# --- Catalogo RouterAI (OPENCODE_MODELS_PATH) ------------------------------
MODELS_SRC=""
if [ -z "${OPENCODE_MODELS_PATH:-}" ]; then
    for c in "$SCRIPT_DIR/models-routerai.catalog" \
            "$SCRIPT_DIR/models.json.gz" "$SCRIPT_DIR/models.json" \
            "$TASKER_DIR/models-routerai.catalog" \
            "$HOME/.config/opencode-android/models-routerai.catalog" \
            "$HOME/.config/opencode-android/models.json"; do
        if [ -f "$c" ]; then MODELS_SRC="$c"; break; fi
    done
fi
MODELS_LOCAL="$HOME/.config/opencode-android/models.json"
if [ -z "${OPENCODE_MODELS_PATH:-}" ] && [ -n "$MODELS_SRC" ]; then
    mkdir -p "$HOME/.config/opencode-android" 2>/dev/null || true
    if gzip -t "$MODELS_SRC" >/dev/null 2>&1; then
        gzip -dc "$MODELS_SRC" > "$MODELS_LOCAL.tmp" 2>/dev/null \
            && mv "$MODELS_LOCAL.tmp" "$MODELS_LOCAL"
    else
        cp "$MODELS_SRC" "$MODELS_LOCAL" 2>/dev/null || true
    fi
fi
MODELS_IN_PROOT=""
if [ -n "${OPENCODE_MODELS_PATH:-}" ]; then
    MODELS_IN_PROOT="$OPENCODE_MODELS_PATH"
elif [ -f "$MODELS_LOCAL" ]; then
    # /tmp dentro del proot es $OC_TMP: no hace falta escribir en el rootfs.
    if cp "$MODELS_LOCAL" "$OC_TMP/models.json" 2>/dev/null; then
        MODELS_IN_PROOT="/tmp/models.json"
    fi
fi
if [ -n "$MODELS_IN_PROOT" ]; then
    log "catalogo de modelos (RouterAI): $MODELS_IN_PROOT"
else
    log "AVISO: sin models-routerai.catalog junto al script; se usa el catalogo por defecto de opencode"
fi

# --- Arranque dentro del proot ---------------------------------------------
PROOT_BIN="$(command -v proot 2>/dev/null || true)"
if [ -z "$PROOT_BIN" ] && [ -x "$PREFIX/bin/proot" ]; then PROOT_BIN="$PREFIX/bin/proot"; fi
if [ -z "$PROOT_BIN" ]; then
    log "ERROR: no se encontro el binario proot en Termux"
    exit 43
fi
if [ ! -f "$ROOTFS/tmp/.keep" ]; then
    mkdir -p "$ROOTFS/tmp" 2>/dev/null || true
fi

PROOT_HOME="${OPENCODE_PROOT_HOME:-/root}"
case "$PROOT_HOME" in
    ""|"/") PROOT_HOME="/" ;;
    *) PROOT_HOME="${PROOT_HOME%/}" ;;
esac
WORKDIR="${OPENCODE_WORKDIR:-$PROOT_HOME}"
if [ "$PROOT_HOME" != "/" ]; then
    mkdir -p "$ROOTFS$PROOT_HOME" 2>/dev/null || true
fi
if [ -z "$PASS" ]; then
    PASS="${OPENCODE_PASSWORD:-${OPENCODE_SERVER_PASSWORD:-}}"
fi
PROOT_PATH_PREFIX="${PROOT_HOME%/}"

declare -a PROOT_ARGS=(
    "--kill-on-exit"
    "--link2symlink"
    "--sysvipc"
    "--change-id=0:0"
    "--rootfs=$ROOTFS"
    "--cwd=$PROOT_HOME"
)
for spec in "${BINDS[@]:-}"; do
    [ -n "$spec" ] || continue
    PROOT_ARGS+=("--bind=$spec")
done

declare -a RUN_ENV=(
    "HOME=$PROOT_HOME"
    "USER=root"
    "LOGNAME=root"
    "SHELL=/bin/bash"
    "LANG=C.UTF-8"
    "LC_ALL=C.UTF-8"
    "TERM=xterm-256color"
    "PATH=$PROOT_PATH_PREFIX/.opencode/bin:$PROOT_PATH_PREFIX/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    "TMPDIR=/tmp"
    "OPENCODE_DISABLE_AUTOUPDATE=1"
    "OPENCODE_PORT=$PORT"
    "OPENCODE_WORKDIR=$WORKDIR"
)
if [ -n "$PASS" ]; then
    RUN_ENV+=("OPENCODE_PASSWORD=$PASS" "OPENCODE_SERVER_PASSWORD=$PASS")
fi
if [ -n "$MODELS_IN_PROOT" ]; then
    RUN_ENV+=("OPENCODE_MODELS_PATH=$MODELS_IN_PROOT" "OPENCODE_DISABLE_MODELS_FETCH=1")
fi
if [ -n "${ROUTERAI_API_KEY:-}" ]; then
    RUN_ENV+=("ROUTERAI_API_KEY=$ROUTERAI_API_KEY")
else
    for keyfile in "$TASKER_DIR/routerai.key" \
            "$HOME/.config/opencode-android/routerai.key"; do
        if [ -f "$keyfile" ]; then
            key="$(tr -d '\r\n' < "$keyfile" 2>/dev/null || true)"
            if [ -n "$key" ]; then
                RUN_ENV+=("ROUTERAI_API_KEY=$key")
                break
            fi
        fi
    done
fi
for v in HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy; do
    eval "val=\${$v:-}"
    if [ -n "${val:-}" ]; then RUN_ENV+=("$v=$val"); fi
done

INNER='export PATH="$HOME/.opencode/bin:$HOME/.local/bin:$HOME/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH";
cd "${OPENCODE_WORKDIR:-$HOME}" 2>/dev/null || cd "$HOME" 2>/dev/null || cd /;
OCBIN="$(command -v opencode 2>/dev/null || true)";
if [ -z "$OCBIN" ] && [ -x "$HOME/.opencode/bin/opencode" ]; then OCBIN="$HOME/.opencode/bin/opencode"; fi;
if [ -z "$OCBIN" ]; then echo "opencode no encontrado dentro del proot"; exit 127; fi;
echo $$ > "/tmp/opencode-server-'"$PORT"'.pid";
exec "$OCBIN" serve --hostname 127.0.0.1 --port '"$PORT"' --print-logs --log-level info'

: > "$LOG" 2>/dev/null || true
rm -f "$HOST_PIDFILE" "$INNER_PIDFILE" 2>/dev/null || true
log "arrancando opencode serve en 127.0.0.1:$PORT (log: $LOG)"
# Mantiene vivo Termux mientras corre el servidor (igual que el script manual).
if command -v termux-wake-lock >/dev/null 2>&1; then
    termux-wake-lock >/dev/null 2>&1 || true
fi
if command -v setsid >/dev/null 2>&1; then
    nohup setsid env "${RUN_ENV[@]}" "$PROOT_BIN" "${PROOT_ARGS[@]}" \
        /bin/sh -lc "$INNER" >> "$LOG" 2>&1 < /dev/null &
else
    nohup env "${RUN_ENV[@]}" "$PROOT_BIN" "${PROOT_ARGS[@]}" \
        /bin/sh -lc "$INNER" >> "$LOG" 2>&1 < /dev/null &
fi
echo $! > "$HOST_PIDFILE" 2>/dev/null || true
disown 2>/dev/null || true

# Espera breve para detectar fallos inmediatos (rootfs sin opencode, etc.).
for _ in $(seq 1 12); do
    if health_alive; then
        log "servidor listo en 127.0.0.1:$PORT"
        exit 0
    fi
    if ! pid_alive "$HOST_PIDFILE"; then
        log "ERROR: el proceso proot termino antes de levantar el servidor; mira $LOG"
        tail -n 20 "$LOG" >&2 2>/dev/null || true
        exit 44
    fi
    sleep 1
done
log "proceso lanzado; el servidor puede tardar unos segundos mas (mira $LOG)"
exit 0
