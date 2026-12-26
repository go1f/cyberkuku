#!/bin/zsh
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
tap_dir="${1:-$(brew --repository go1f/tap)}"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$project_root/App/Info.plist")"
sha_file="$project_root/release/Mokuku-${version}-macOS-arm64.zip.sha256"

if [[ ! -f "$sha_file" ]]; then
  printf 'Missing sha256 file: %s\n' "$sha_file" >&2
  exit 1
fi
if [[ ! -d "$tap_dir" ]]; then
  printf 'Tap directory not found: %s\n' "$tap_dir" >&2
  exit 1
fi

sha256="$(awk '{print $1}' "$sha_file")"
mkdir -p "$tap_dir/Casks"

cat > "$tap_dir/Casks/mokuku.rb" <<EOF
cask "mokuku" do
  version "${version}"
  sha256 "${sha256}"

  url "https://github.com/go1f/mokuku/releases/download/v#{version}/Mokuku-#{version}-macOS-arm64.zip"
  name "Mokuku"
  desc "Hand-drawn macOS desktop companion for posture awareness and task thread recall"
  homepage "https://github.com/go1f/mokuku"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Mokuku.app"

  uninstall quit: "com.kojyufu.mokuku"

  zap trash: [
    "~/Library/Application Support/Mokuku",
    "~/Library/Caches/com.kojyufu.mokuku",
    "~/Library/Preferences/com.kojyufu.mokuku.plist",
  ]

  caveats <<~EOS
    Mokuku is self-signed locally rather than Apple-notarized.
    If macOS warns on first launch, clear the quarantine flag once:
      xattr -cr /Applications/Mokuku.app

    Grant Camera permission to enable posture awareness and Accessibility
    permission if you want window-title-based task thread recall.
    Future updates are supported directly inside Mokuku Settings -> Updates.
  EOS
end
EOF

printf 'Updated %s/Casks/mokuku.rb to version %s (sha256 %s)\n' "$tap_dir" "$version" "$sha256"
