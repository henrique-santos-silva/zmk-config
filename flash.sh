#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IMAGE="zmkfirmware/zmk-build-arm:stable"
BOARD="nice_nano"
VOLUME="zmk-west-cache"
OUTPUT_DIR="$SCRIPT_DIR/firmware"

usage() {
    echo "Usage: $0 <left|right|both> [--flash] [--update]"
    echo ""
    echo "Options:"
    echo "  --flash    Flash after build (waits for bootloader)"
    echo "  --update   Run 'west update' (needed on first run or to update ZMK)"
    exit 1
}

# Parse args
SIDE="${1:-}"
[[ -z "$SIDE" ]] && usage
FLASH=false
DO_UPDATE=false
shift
for arg in "$@"; do
    case "$arg" in
        --flash)  FLASH=true ;;
        --update) DO_UPDATE=true ;;
        *)        usage ;;
    esac
done

case "$SIDE" in
    left)  SIDES=("corne_left") ;;
    right) SIDES=("corne_right") ;;
    both)  SIDES=("corne_left" "corne_right") ;;
    *)     echo "Invalid side: $SIDE (use left, right, or both)"; exit 1 ;;
esac

mkdir -p "$OUTPUT_DIR"

# Build update command
UPDATE_CMD="echo 'Skipping west update (use --update to fetch latest ZMK)'"
if [[ "$DO_UPDATE" == true ]]; then
    UPDATE_CMD="west update --narrow"
fi

# Build
for SHIELD in "${SIDES[@]}"; do
    echo "=== Building $SHIELD ==="
    docker run --rm \
        -v "$VOLUME:/build" \
        -v "$SCRIPT_DIR/config:/build/config:ro" \
        -v "$OUTPUT_DIR:/output" \
        "$IMAGE" \
        sh -c "
            cd /build && \
            west init -l config 2>/dev/null || true && \
            $UPDATE_CMD && \
            west zephyr-export && \
            west build -s zmk/app -b $BOARD -d build_${SHIELD} -- -DSHIELD=$SHIELD -DZMK_CONFIG=/build/config && \
            cp build_${SHIELD}/zephyr/zmk.uf2 /output/${SHIELD}.uf2
        "
    echo "=== Built: $OUTPUT_DIR/${SHIELD}.uf2 ==="
done

# Flash
if [[ "$FLASH" == true ]]; then
    for SHIELD in "${SIDES[@]}"; do
        UF2="$OUTPUT_DIR/${SHIELD}.uf2"
        echo ""
        echo "=== Flash $SHIELD ==="
        echo "Put the ${SHIELD#corne_} half into bootloader mode (double-tap reset)."
        echo "Waiting for UF2 drive..."

        MOUNT=""
        while [[ -z "$MOUNT" ]]; do
            # Check if already mounted
            MOUNT=$(lsblk -o MOUNTPOINT,LABEL -rn 2>/dev/null | grep -i "NICENANO\|NRF52BOOT" | awk '{print $1}' | grep "^/" | head -1 || true)
            if [[ -z "$MOUNT" ]]; then
                # Find unmounted device by label and mount it
                DEV=$(lsblk -o PATH,LABEL -rn 2>/dev/null | grep -i "NICENANO\|NRF52BOOT" | awk '{print $1}' | head -1 || true)
                if [[ -n "$DEV" ]]; then
                    MOUNT="/tmp/zmk-flash"
                    mkdir -p "$MOUNT"
                    sudo mount "$DEV" "$MOUNT" 2>/dev/null || MOUNT=""
                fi
            fi
            [[ -z "$MOUNT" ]] && sleep 1
        done

        echo "Found: $MOUNT"
        sudo cp "$UF2" "$MOUNT/"
        sync
        echo "=== Flashed $SHIELD ==="

        # Wait for unmount before next side
        if [[ "${#SIDES[@]}" -gt 1 && "$SHIELD" == "${SIDES[0]}" ]]; then
            echo "Waiting for device to reboot..."
            sleep 3
        fi
    done
fi

echo ""
echo "Done. Firmware files in: $OUTPUT_DIR/"
