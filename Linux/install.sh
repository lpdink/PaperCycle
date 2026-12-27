#!/bin/bash
set -euo pipefail
cd "$(dirname -- "$0")"

case ${XDG_DATA_HOME:-} in
    /*) data_dir=$XDG_DATA_HOME ;;
    *) data_dir=$HOME/.local/share ;;
esac
install_dir=$data_dir/papercycle
applications_dir=$data_dir/applications

modules=(app.py desktop.py engine.py)
if [[ -f bing.py ]]; then
    modules+=(bing.py)
fi
for file in papercycle "${modules[@]}" ../Resources/ui.html ../LICENSE; do
    if [[ ! -f "$file" || ! -r "$file" ]]; then
        printf 'PaperCycle installation file is missing or unreadable: %s\n' "$file" >&2
        exit 1
    fi
done

if [[ ! . -ef "$install_dir/Linux" ]]; then
    install -d -m 0755 "$install_dir/Linux" "$install_dir/Resources"
    install -m 0755 papercycle "$install_dir/Linux/"
    install -m 0644 "${modules[@]}" "$install_dir/Linux/"
    install -m 0644 ../Resources/ui.html "$install_dir/Resources/"
    install -m 0644 ../LICENSE "$install_dir/"
fi

# Keep the executable token fixed so desktop launchers can validate it before
# expanding field codes. Exec arguments also undergo desktop entry unescaping.
exec_dir=$install_dir/Linux
exec_dir=${exec_dir//%/%%}
exec_dir=${exec_dir//\\/\\\\\\\\}
exec_dir=${exec_dir//\"/\\\\\"}
exec_dir=${exec_dir//\`/\\\\\`}
exec_dir=${exec_dir//\$/\\\\\$}
exec_dir=${exec_dir//$'\n'/\\n}
exec_dir=${exec_dir//$'\r'/\\r}
exec_dir=${exec_dir//$'\t'/\\t}

mkdir -p -- "$applications_dir"
desktop_entry=$(mktemp "$applications_dir/.papercycle.XXXXXX")
trap 'rm -f -- "$desktop_entry"' EXIT
cat > "$desktop_entry" <<EOF
[Desktop Entry]
Type=Application
Name=PaperCycle
Comment=Rotate desktop wallpapers and fetch Bing daily images
Exec=/usr/bin/env -C "$exec_dir" ./papercycle
Icon=preferences-desktop-wallpaper
Terminal=false
Categories=Utility;
EOF
chmod 0644 "$desktop_entry"
mv -fT -- "$desktop_entry" "$applications_dir/com.abiter.papercycle.desktop"
printf 'Installed PaperCycle at %s\nOpen PaperCycle from your application menu.\n' "$install_dir"
