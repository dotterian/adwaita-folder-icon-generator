#!/bin/bash

# Parse arguments
INSTALL_MODE=false
OVERLAY_SVG=""
CUSTOM_NAME=""

while [[ $# -gt 0 ]]; do
  case $1 in
    -i)
      INSTALL_MODE=true
      shift # past argument
      ;;
    -n)
      CUSTOM_NAME="$2"
      shift # past argument
      shift # past value
      ;;
    -*)
      echo "Unknown option $1"
      exit 1
      ;;
    *)
      if [ -z "$OVERLAY_SVG" ]; then
        OVERLAY_SVG="$1"
      else
        echo "Too many arguments"
        exit 1
      fi
      shift
      ;;
  esac
done

if [ -z "$OVERLAY_SVG" ]; then
    echo "Usage: $0 [-i] [-n <name>] <path_to_overlay.svg>"
    exit 1
fi

if [ -n "$CUSTOM_NAME" ]; then
    OVERLAY_NAME="$CUSTOM_NAME"
else
    OVERLAY_NAME=$(basename "$OVERLAY_SVG" .svg)
fi

# Standard icon paths
ICON_PATHS=(
    "$HOME/.local/share/icons"
    "$HOME/.icons"
    "/usr/share/icons"
)

# Target icons to look for (scalable folder)
TARGET_ICON="scalable/places/folder.svg"

# Temporary file for the overlay content
OVERLAY_CONTENT_FILE=$(mktemp)

# Extract content from overlay SVG (everything between <svg> tags)
# We assume the input is a valid SVG.
sed -n '/<svg/,/<\/svg>/p' "$OVERLAY_SVG" | sed '1d;$d' > "$OVERLAY_CONTENT_FILE"

# Fallback for single line SVG
if [ ! -s "$OVERLAY_CONTENT_FILE" ]; then
     cat "$OVERLAY_SVG" | sed -e 's/.*<svg[^>]*>//' -e 's/<\/svg>.*//' > "$OVERLAY_CONTENT_FILE"
fi

echo "Searching for Adwaita themes..."

# Temporary file for installation script
INSTALL_SCRIPT=$(mktemp)
echo "#!/bin/bash" > "$INSTALL_SCRIPT"

for icon_dir in "${ICON_PATHS[@]}"; do
    if [ -d "$icon_dir" ]; then
        # Find directories starting with Adwaita
        # Use mapfile to read into array to prevent stdin hijacking for sudo
        mapfile -t FOUND_THEMES < <(find "$icon_dir" -maxdepth 1 -type d -name "Adwaita*")
        
        for theme_path in "${FOUND_THEMES[@]}"; do
            theme_name=$(basename "$theme_path")
            base_icon_path="$theme_path/$TARGET_ICON"

            if [ -f "$base_icon_path" ]; then
                echo "Found theme: $theme_name"
                
                # Create output directory
                output_dir="output/$theme_name"
                mkdir -p "$output_dir"
                output_file="$output_dir/folder-$OVERLAY_NAME.svg"
                
                # Composition
                # 1. Extract Dark Color
                # Heuristic: Find first hex color in fill="..." or style="fill:..." that is NOT standard Adwaita Blue.
                # Regex matches: fill="#......" or fill:#...... or fill=#......
                
                RAW_FILLS=$(grep -oE 'fill[:=]"?#[0-9a-fA-F]{6}' "$base_icon_path" | cut -d'#' -f2)
                
                # Filter out standard Adwaita blues (case insensitive)
                # Standard blues: 438de6, 62a0ea, a4caee, c0d5ea, afd4ff
                # We expect RAW_FILLS to be a newline-separated list of hex codes (without hash)
                
                UNIQUE_COLOR=$(echo "$RAW_FILLS" | grep -vE -i '438de6|62a0ea|a4caee|c0d5ea|afd4ff' | head -n 1)
                
                if [ -n "$UNIQUE_COLOR" ]; then
                    DARK_COLOR="#$UNIQUE_COLOR"
                else
                    # Fallback: take the first color found
                    FIRST_COLOR=$(echo "$RAW_FILLS" | head -n 1)
                    if [ -n "$FIRST_COLOR" ]; then
                        DARK_COLOR="#$FIRST_COLOR"
                    else
                        DARK_COLOR="#000000"
                    fi
                fi

                # 2. Analyze Overlay Geometry
                VB_DATA=$(grep -oE 'viewBox="[^"]+"' "$OVERLAY_SVG" | head -n 1 | cut -d'"' -f2)
                
                if [ -n "$VB_DATA" ]; then
                    read -r VB_X VB_Y VB_W VB_H <<< $(echo "$VB_DATA" | awk '{print $1, $2, $3, $4}')
                else
                   VB_W=$(grep -oE 'width="[^"]+"' "$OVERLAY_SVG" | head -n 1 | cut -d'"' -f2 | sed 's/[a-z]*//g')
                   VB_H=$(grep -oE 'height="[^"]+"' "$OVERLAY_SVG" | head -n 1 | cut -d'"' -f2 | sed 's/[a-z]*//g')
                   VB_X=0
                   VB_Y=0
                fi
                
                if [ -z "$VB_W" ] || [ -z "$VB_H" ]; then
                    VB_W=16
                    VB_H=16
                    VB_X=0
                    VB_Y=0
                fi

                # 3. Calculate Transform
                TRANSFORM_DATA=$(awk -v w="$VB_W" -v h="$VB_H" -v x="$VB_X" -v y="$VB_Y" 'BEGIN {
                    target_w = 55;
                    target_h = 55;
                    center_x = 64;
                    center_y = 77;
                    
                    scale_w = target_w / w;
                    scale_h = target_h / h;
                    if (scale_w < scale_h) scale = scale_w; else scale = scale_h;
                    
                    final_w = w * scale;
                    final_h = h * scale;
                    
                    trans_x = center_x - (x + w / 2.0) * scale;
                    trans_y = center_y - (y + h / 2.0) * scale;
                    
                    printf "%.4f %.4f %.4f", trans_x, trans_y, scale;
                }')
                
                read -r TX TY SCALE <<< "$TRANSFORM_DATA"
                
                # 4. Inject
                # Clean the base icon: Remove any previous overlay (starting with our known transform tag)
                # and remove the closing SVG tag.
                sed '/<g transform="translate/,$d' "$base_icon_path" | grep -v "</svg>" > "$output_file"
                
                # Detect Clean Mode (Stroke vs Fill)
                # Check for stroke attributes that are not "none" AND don't have stroke-opacity="0"
                HAS_STROKE=$(grep -iE 'stroke="[^"]+"' "$OVERLAY_SVG" | grep -vi 'stroke="none"' | grep -vi 'stroke-opacity="0"')
                
                # Extract stroke attributes from root SVG to preserve styling (e.g. rounded caps)
                S_WIDTH=$(grep -oE 'stroke-width="[^"]+"' "$OVERLAY_SVG" | head -n 1 | cut -d'"' -f2)
                S_CAP=$(grep -oE 'stroke-linecap="[^"]+"' "$OVERLAY_SVG" | head -n 1 | cut -d'"' -f2)
                S_JOIN=$(grep -oE 'stroke-linejoin="[^"]+"' "$OVERLAY_SVG" | head -n 1 | cut -d'"' -f2)
                
                EXTRA_STYLES=""
                [ -n "$S_WIDTH" ] && EXTRA_STYLES="$EXTRA_STYLES stroke-width:$S_WIDTH;"
                [ -n "$S_CAP" ] && EXTRA_STYLES="$EXTRA_STYLES stroke-linecap:$S_CAP;"
                [ -n "$S_JOIN" ] && EXTRA_STYLES="$EXTRA_STYLES stroke-linejoin:$S_JOIN;"
                
                EXTRA_ATTRS=""
                [ -n "$S_WIDTH" ] && EXTRA_ATTRS="$EXTRA_ATTRS stroke-width=\"$S_WIDTH\""
                [ -n "$S_CAP" ] && EXTRA_ATTRS="$EXTRA_ATTRS stroke-linecap=\"$S_CAP\""
                [ -n "$S_JOIN" ] && EXTRA_ATTRS="$EXTRA_ATTRS stroke-linejoin=\"$S_JOIN\""

                if [ -n "$HAS_STROKE" ]; then
                    # Stroke Mode
                    echo "<g xmlns:xlink=\"http://www.w3.org/1999/xlink\" transform=\"translate($TX $TY) scale($SCALE)\" stroke=\"$DARK_COLOR\" fill=\"none\" $EXTRA_ATTRS style=\"stroke:$DARK_COLOR; fill:none; $EXTRA_STYLES\">" >> "$output_file"
                else
                    # Fill Mode (Default)
                    echo "<g xmlns:xlink=\"http://www.w3.org/1999/xlink\" transform=\"translate($TX $TY) scale($SCALE)\" fill=\"$DARK_COLOR\" $EXTRA_ATTRS style=\"fill:$DARK_COLOR; $EXTRA_STYLES\">" >> "$output_file"
                fi
                
                # Inject content, stripping existing fills and strokes while preserving clip-path
                python3 -c "
import sys, re
content = sys.stdin.read()
# Remove fill and stroke attributes
content = re.sub(r'\s(fill|stroke)=\"[^\"]*\"', '', content)
# Clean style attribute to remove only fill/stroke related properties
def clean_style(match):
    style_content = match.group(1)
    props = [p.strip() for p in style_content.split(';') if p.strip()]
    cleaned = [p for p in props if not (p.lower().startswith('fill:') or p.lower().startswith('stroke:'))]
    return ' style=\"' + '; '.join(cleaned) + (';' if cleaned else '') + '\"' if cleaned else ''
content = re.sub(r'\sstyle=\"([^\"]*)\"', clean_style, content)
sys.stdout.write(content)
" < "$OVERLAY_CONTENT_FILE" >> "$output_file"
                
                echo '</g>' >> "$output_file"
                echo "</svg>" >> "$output_file"
                
                echo "Generated: $output_file"

                # 5. Queue Installation
                if [ "$INSTALL_MODE" = true ]; then
                    # Use absolute path for source file to avoid issues with sudo execution context
                    ABS_OUTPUT_FILE="$(pwd)/$output_file"
                    # DEST_FILE is the directory of the base icon + folder-<overlay>.svg
                    DEST_DIR=$(dirname "$base_icon_path")
                    DEST_FILE="$DEST_DIR/folder-$OVERLAY_NAME.svg"
                    echo "cp \"$ABS_OUTPUT_FILE\" \"$DEST_FILE\"" >> "$INSTALL_SCRIPT"
                    
                    # Reset icon cache (only if index.theme exists)
                    if [ -f "$theme_path/index.theme" ]; then
                        # Avoid duplicates
                        if ! grep -q "gtk-update-icon-cache.*$theme_path" "$INSTALL_SCRIPT"; then
                            echo "gtk-update-icon-cache $theme_path" >> "$INSTALL_SCRIPT"
                        fi
                    fi
                fi
            fi
        done
    fi
done

# Execute Batch Installation
if [ "$INSTALL_MODE" = true ]; then
    NUM_INSTALLS=$(wc -l < "$INSTALL_SCRIPT")
    # subtract 1 for the shebang
    NUM_INSTALLS=$((NUM_INSTALLS - 1))
    
    if [ "$NUM_INSTALLS" -gt 0 ]; then
        echo "Installing $NUM_INSTALLS icons..."
        
        echo "Requesting root privileges to install icons..."
        sudo bash "$INSTALL_SCRIPT"
        echo "Installation complete."
    else
        echo "No icons to install."
    fi
fi
rm "$INSTALL_SCRIPT"

rm "$OVERLAY_CONTENT_FILE"
echo "Done."

