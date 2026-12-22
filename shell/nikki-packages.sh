#!/bin/sh

# Verify a pinned dashboard release or the SHA-256 published alongside a GeoX file.
download_nikki_asset() (
    # Upstream URL, staging path and optional pinned digest.
    url=$1
    destination=$2
    digest=${3:-}
    if [ -z "$digest" ]; then
        digest=$(wget -q -t 3 -T 60 -O - "$url.sha256sum") || {
            echo "Error: unable to download checksum: $url.sha256sum" >&2
            exit 1
        }
        # Trust only the hash, not the filename from the remote checksum file.
        digest=${digest%%[[:space:]]*}
    fi

    if ! wget -q -t 3 -T 60 -O "$destination" "$url" || [ ! -s "$destination" ]; then
        echo "Error: unable to download Nikki asset: $url" >&2
        exit 1
    fi
    printf '%s  %s\n' "$digest" "$destination" | sha256sum -c -
)

# Stage the complete offline bundle before copying it into ImageBuilder's FILES overlay.
prepare_nikki_assets() (
    # Nikki starts Mihomo with -d /etc/nikki/run and external-ui: ui.
    run_dir=files/etc/nikki/run
    # Use system fonts to save flash without depending on a font CDN.
    ui_url=https://github.com/Zephyruso/zashboard/releases/download/v3.30.0/dist-no-fonts.zip
    ui_sha256=ec794e7c4daf4c839ecbc0a1292fdaf7bc7a6e3e4a4ce284db2b32379145c278
    # MetaCubeX publishes refreshed GeoX files under the latest tag.
    geox_url=https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest
    # Keep archives and partial downloads outside the image, even on failure.
    stage=$(mktemp -d .nikki-assets.XXXXXX) || exit 1
    trap 'rm -rf "$stage"' EXIT

    echo "Downloading Nikki dashboard and GeoX data"
    download_nikki_asset "$ui_url" "$stage/ui.zip" "$ui_sha256" || exit 1
    unzip -q "$stage/ui.zip" -d "$stage" || exit 1
    if [ ! -s "$stage/dist/index.html" ] || [ ! -d "$stage/dist/assets" ]; then
        echo "Error: invalid Zashboard archive" >&2
        exit 1
    fi

    # Include both GeoIP formats so switching between DAT and MMDB works offline.
    download_nikki_asset "$geox_url/geosite.dat" "$stage/GeoSite.dat" || exit 1
    download_nikki_asset "$geox_url/geoip.dat" "$stage/GeoIP.dat" || exit 1
    download_nikki_asset "$geox_url/country.mmdb" "$stage/Country.mmdb" || exit 1
    download_nikki_asset "$geox_url/GeoLite2-ASN.mmdb" "$stage/ASN.mmdb" || exit 1

    mkdir -p "$run_dir/ui" || exit 1
    cp -R "$stage/dist/." "$run_dir/ui/" || exit 1
    cp "$stage"/*.dat "$stage"/*.mmdb "$run_dir/" || exit 1
    echo "Nikki dashboard and GeoX data are ready in $run_dir"
)

# Download the Nikki feed packages needed by the ImageBuilder image step.
prepare_nikki_packages() {
    branch="$1"
    format="$2"
    feed_arch=$(sed -n 's/^CONFIG_TARGET_ARCH_PACKAGES="\([^"]*\)"/\1/p' .config)
    feed_arch=${feed_arch:-$(sed -n 's/^CONFIG_ARCH="\([^"]*\)"/\1/p' .config)}

    if [ -z "$feed_arch" ]; then
        echo "Error: unable to determine ImageBuilder target architecture"
        return 1
    fi

    feed_url="https://nikkinikki.pages.dev/$branch/$feed_arch/nikki"
    mkdir -p packages
    echo "Downloading Nikki packages for $branch/$feed_arch"

    index_json=$(wget -qO- "$feed_url/index.json") || {
        echo "Error: unable to download Nikki package index: $feed_url/index.json"
        return 1
    }
    index_json=$(printf '%s' "$index_json" | tr -d '\n')

    nikki_version=$(printf '%s' "$index_json" | sed -n 's/.*"nikki"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    mihomo_version=$(printf '%s' "$index_json" | sed -n 's/.*"mihomo-meta"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    luci_version=$(printf '%s' "$index_json" | sed -n 's/.*"luci-app-nikki"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    i18n_version=$(printf '%s' "$index_json" | sed -n 's/.*"luci-i18n-nikki-zh-cn"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')

    if [ -z "$nikki_version" ] || [ -z "$mihomo_version" ] || \
        [ -z "$luci_version" ] || [ -z "$i18n_version" ]; then
        echo "Error: Nikki package index is missing a required package version"
        return 1
    fi

    if [ "$format" = "ipk" ]; then
        packages="nikki_${nikki_version}_${feed_arch}.ipk mihomo-meta_${mihomo_version}_${feed_arch}.ipk luci-app-nikki_${luci_version}_all.ipk luci-i18n-nikki-zh-cn_${i18n_version}_all.ipk"
    elif [ "$format" = "apk" ]; then
        packages="nikki-${nikki_version}.apk mihomo-meta-${mihomo_version}.apk luci-app-nikki-${luci_version}.apk luci-i18n-nikki-zh-cn-${i18n_version}.apk"
    else
        echo "Error: unsupported Nikki package format: $format"
        return 1
    fi

    for package_file in $packages; do
        if ! wget -q "$feed_url/$package_file" -P packages; then
            echo "Error: unable to download Nikki package: $feed_url/$package_file"
            return 1
        fi
    done

    prepare_nikki_assets || return 1

    NIKKI_PACKAGES="nikki mihomo-meta luci-app-nikki luci-i18n-nikki-zh-cn"
    export NIKKI_PACKAGES
    echo "Nikki packages are ready: $NIKKI_PACKAGES"
}
