#!/bin/bash
# Build Graphite-Dune: Graphite-Dark with its hard-coded greys replaced by the named colors in
# ~/.config/themes/current/colors-gtk.css, so GTK follows the wallpaper palette.
# Run once, and again after updating Graphite-Dark.
# build-gtk-theme.sh [themes-dir]
set -euo pipefail
themes="${1:-$HOME/.local/share/themes}"
src="$HOME/.local/share/themes/Graphite-Dark"
dst="$themes/Graphite-Dune"

for v in 3.0 4.0; do
    mkdir -p "$dst/gtk-$v"
    ln -sfn "$src/gtk-$v/assets" "$dst/gtk-$v/assets"
    {
        # Graphite's own greys, used when no palette is loaded.
        cat <<'CSS'
@define-color window_bg_color #2C2C2C;
@define-color window_fg_color white;
@define-color view_bg_color #242424;
@define-color popover_bg_color #3C3C3C;
@define-color accent_bg_color #E0E0E0;
@define-color accent_fg_color rgba(0, 0, 0, 0.87);
@define-color error_color #F28B82;
@define-color warning_color #FDD633;
@define-color success_color #81C995;
CSS
        sed -E \
            -e '/^@define-color (window_bg|window_fg|view_bg|popover_bg|accent_bg|accent_fg|error|warning|success)_color /d' \
            -e 's/#2c2c2c\b/@window_bg_color/gI' \
            -e 's/#(242424|212121|1d1d1d)\b/@view_bg_color/gI' \
            -e 's/#3c3c3c\b/@popover_bg_color/gI' \
            -e 's/#414141\b/mix(@window_bg_color, @accent_bg_color, 0.3)/gI' \
            -e 's/#505050\b/@popover_bg_color/gI' \
            -e 's/#4b4b4b\b/alpha(@window_fg_color, 0.2)/gI' \
            -e 's/#e0e0e0\b/@accent_bg_color/gI' \
            -e 's/#c7c7c7\b/shade(@accent_bg_color, 0.88)/gI' \
            -e 's/rgba\(224, 224, 224, ([0-9.]+)\)/alpha(@accent_bg_color, \1)/g' \
            -e 's/#f28b82\b/@error_color/gI' \
            -e 's/#fdd633\b/@warning_color/gI' \
            -e 's/#81c995\b/@success_color/gI' \
            -e 's/rgba\(255, 255, 255, ([0-9.]+)\)/alpha(@window_fg_color, \1)/g' \
            -e 's/([ :,(])white\b/\1@window_fg_color/g' \
            -e 's/(^|[ ;{])(color|_selected_fg_color):? rgba\(0, 0, 0, 0\.87\)/\1\2: @accent_fg_color/g' \
            "$src/gtk-$v/gtk.css"
    } > "$dst/gtk-$v/gtk.css"
    ln -sfn gtk.css "$dst/gtk-$v/gtk-dark.css"
done
sed 's/Graphite-Dark/Graphite-Dune/g' "$src/index.theme" > "$dst/index.theme"
