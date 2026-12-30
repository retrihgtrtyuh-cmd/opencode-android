#!/data/data/com.termux/files/usr/bin/bash
# Instalacion de un solo uso en Termux para el modo Termux de OpenCode Android.
#
# Copia start-opencode-server.sh y el catalogo RouterAI a ~/.termux/tasker,
# deja el script ejecutable, activa allow-external-apps en termux.properties
# y recarga la configuracion de Termux.
#
# Uso (en Termux):
#   bash /sdcard/no-code-project/UIX-obertka/opencode-android/scripts/setup-termux.sh
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
HOME="${HOME:-/data/data/com.termux/files/home}"
TASKER_DIR="$HOME/.termux/tasker"
PROPS="$HOME/.termux/termux.properties"

mkdir -p "$TASKER_DIR" "$HOME/.termux"
cp "$SRC_DIR/start-opencode-server.sh" "$TASKER_DIR/start-opencode-server.sh"
if [ -f "$SRC_DIR/models-routerai.catalog" ]; then
    cp "$SRC_DIR/models-routerai.catalog" "$TASKER_DIR/models-routerai.catalog"
fi
chmod +x "$TASKER_DIR/start-opencode-server.sh"

if grep -Eq '^[[:space:]]*allow-external-apps[[:space:]]*=[[:space:]]*true[[:space:]]*$' "$PROPS" 2>/dev/null; then
    echo "==> allow-external-apps ya estaba activado"
else
    # Desactiva una linea previa con false si existe y anade la correcta.
    if [ -f "$PROPS" ]; then
        sed -i -E 's/^[[:space:]]*allow-external-apps[[:space:]]*=.*$/allow-external-apps = true/' "$PROPS" 2>/dev/null || true
    fi
    if ! grep -Eq '^[[:space:]]*allow-external-apps[[:space:]]*=[[:space:]]*true[[:space:]]*$' "$PROPS" 2>/dev/null; then
        printf '\nallow-external-apps = true\n' >> "$PROPS"
    fi
    echo "==> allow-external-apps = true anadido a $PROPS"
fi

if command -v termux-reload-settings >/dev/null 2>&1; then
    termux-reload-settings >/dev/null 2>&1 || true
fi

echo "==> Script listo: $TASKER_DIR/start-opencode-server.sh"
echo "==> Catalogo RouterAI: $TASKER_DIR/models-routerai.catalog"
echo
echo "Ahora en OpenCode Android concede el permiso 'Ejecutar comandos en Termux'"
echo "(Ajustes > Apps > OpenCode > Permisos > RUN_COMMAND) y abre la app."
