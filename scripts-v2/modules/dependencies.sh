#!/bin/bash
# Veriscope Bare-Metal Scripts - Dependencies Module
# System dependencies installation and updates

# Source required modules
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/helpers.sh"

# ============================================================================
# SYSTEM DEPENDENCIES
# ============================================================================

refresh_dependencies() {
	echo_info "Updating system dependencies..."
	apt-get -y update
	apt-get install -y software-properties-common curl sudo wget build-essential systemd netcat-openbsd bc lsb-release

	# Check Ubuntu version to determine if PPAs are needed
	local ubuntu_version=$(lsb_release -rs 2>/dev/null || echo "24.04")
	local ubuntu_codename=$(lsb_release -cs 2>/dev/null || echo "unknown")
	echo_info "Detected Ubuntu $ubuntu_version ($ubuntu_codename)"

	# Only add PPAs for Ubuntu versions known to be supported (< 25.04)
	# Newer Ubuntu versions ship with PHP 8.4 in default repos
	if [ "$(echo "$ubuntu_version < 25.00" | bc 2>/dev/null || echo 0)" -eq 1 ]; then
		echo_info "Adding ondrej/php and ondrej/nginx PPAs..."
		add-apt-repository -y ppa:ondrej/php || echo_warn "Failed to add ondrej/php PPA"
		add-apt-repository -y ppa:ondrej/nginx || echo_warn "Failed to add ondrej/nginx PPA"
	else
		echo_info "Skipping PPAs (Ubuntu $ubuntu_version has PHP 8.4 in default repos)"
	fi

	# Update package lists after adding PPAs
	apt-get -y update

	# NodeSource setup script does apt update
	curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -

	DEBIAN_FRONTEND=noninteractive apt -y upgrade

	# Install PHP 8.4 and required packages
	DEBIAN_FRONTEND=noninteractive apt-get -qq -y -o Acquire::https::AllowRedirect=false install \
		vim git libsnappy-dev libc6-dev libc6 unzip make jq moreutils \
		php8.4-fpm php8.4-dom php8.4-zip php8.4-mbstring php8.4-curl php8.4-gd php8.4-imagick \
		php8.4-pgsql php8.4-gmp php8.4-redis nodejs build-essential postgresql nginx pwgen certbot

	apt-get install -y protobuf-compiler libtiff5-dev libjpeg8-dev libopenjp2-7-dev zlib1g-dev \
		libfreetype6-dev liblcms2-dev libwebp-dev tcl8.6-dev tk8.6-dev python3-tk python3-pip \
		libharfbuzz-dev libfribidi-dev libxcb1-dev

	git config --global url."https://github.com/".insteadOf git@github.com:
	git config --global url."https://".insteadOf git://

	pg_ctlcluster 12 main start || true

	if ! command -v wscat >/dev/null 2>&1; then
		npm install -g wscat
	fi

	# Install/upgrade Composer
	echo_info "Installing/updating Composer..."
	EXPECTED_CHECKSUM="$(php -r 'copy("https://composer.github.io/installer.sig", "php://stdout");')"
	php -r "copy('https://getcomposer.org/installer', 'composer-setup.php');"
	ACTUAL_CHECKSUM="$(php -r "echo hash_file('sha384', 'composer-setup.php');")"

	if [ "$EXPECTED_CHECKSUM" != "$ACTUAL_CHECKSUM" ]; then
		echo_error "Invalid PHP Composer installer checksum"
		rm composer-setup.php
		exit 1
	fi

	php composer-setup.php --install-dir="/usr/local/bin/" --filename=composer --2
	rm composer-setup.php

	if [ $SERVICE_USER == "serviceuser" ]; then
		chown -R $SERVICE_USER /opt/veriscope/
	fi

	# Setup cron jobs
	cp scripts-v2/ntpdate /etc/cron.daily/
	cp scripts-v2/journald /etc/cron.daily/
	chmod +x /etc/cron.daily/journald
	chmod +x /etc/cron.daily/ntpdate

	/etc/cron.daily/ntpdate

	echo_info "Dependencies refreshed successfully"
	return 0
}

# ============================================================================
# PHP SECURITY UPGRADE
# ============================================================================
# Upgrade the installed php8.4-* packages to the latest build published by the
# ondrej/php PPA (or the distro repo on Ubuntu >= 25.04) and restart php-fpm
# plus the long-running PHP services (horizon, ta-schedule).
#
# Added for the October 2026 "php2shell" advisory (CVE-2026-109618 and
# CVE-2026-109619, pre-auth RCE in PHP core, fixed in 8.4.27). Safe to re-run
# for any future PHP point release.
#
# Environment overrides:
#   PHP_VERSION      PHP series to upgrade (default 8.4)
#   PHP_MIN_VERSION  Fail if the host is still below this after upgrade (default 8.4.27)

PHP_VERSION="${PHP_VERSION:-8.4}"
PHP_MIN_VERSION="${PHP_MIN_VERSION:-8.4.27}"

upgrade_php() {
	echo_info "Upgrading PHP ${PHP_VERSION} packages (minimum required: ${PHP_MIN_VERSION})..."

	local before
	before=$(php${PHP_VERSION} -r 'echo PHP_VERSION;' 2>/dev/null || echo "not installed")
	echo_info "PHP ${PHP_VERSION} before upgrade: ${before}"

	if [ "$before" = "not installed" ]; then
		echo_error "php${PHP_VERSION} is not installed. Run refresh_dependencies first."
		return 1
	fi

	apt-get -y update

	# Only upgrade packages that are already installed; never pull in new ones.
	DEBIAN_FRONTEND=noninteractive apt-get -y -o Acquire::https::AllowRedirect=false \
		--only-upgrade install "php${PHP_VERSION}-*"

	local after
	after=$(php${PHP_VERSION} -r 'echo PHP_VERSION;' 2>/dev/null || echo "unknown")

	if ! php_version_ge "$after" "$PHP_MIN_VERSION"; then
		echo_error "PHP is ${after}, still below ${PHP_MIN_VERSION}."
		echo_error "Check that the ondrej/php PPA (or your distro) has published a newer build for this Ubuntu release."
		return 1
	fi

	if [ "$before" = "$after" ]; then
		echo_info "✓ PHP ${after} is already current, nothing changed"
		return 0
	fi

	# Horizon and ta-schedule are long-running PHP CLI processes and must be
	# restarted to pick up the new binary. ta / ta-wss / ta-node-1 are Node.
	echo_info "Restarting php-fpm and PHP-based services..."
	systemctl restart "php${PHP_VERSION}-fpm"
	systemctl restart nginx
	systemctl restart ta-schedule || true
	systemctl restart horizon || true

	echo_info "✓ PHP upgraded: ${before} -> ${after}"
	return 0
}
