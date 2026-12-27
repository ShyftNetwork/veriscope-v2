#!/bin/bash
# Veriscope Bare-Metal Scripts - System Updates Module
# OS / kernel security updates and interim kernel mitigations

# Source required modules
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/helpers.sh"

# ============================================================================
# KERNEL SECURITY FLOOR
# ============================================================================
# Minimum kernel ABI per upstream series that contains the CVE-2026-46300
# ("Fragnesia", local root, exploited in the wild and chained with php2shell)
# fix on Ubuntu. Bump these as new advisories land.
#   jammy GA 5.15 -> 181, noble GA / jammy HWE 6.8 -> 124,
#   noble HWE 6.17 -> 35, resolute GA 7.0 -> 22

kernel_min_abi() {
	case "$1" in
		5.15) echo 181 ;;
		6.8)  echo 124 ;;
		6.17) echo 35 ;;
		7.0)  echo 22 ;;
		*)    echo "" ;;
	esac
}

# Kernel ABI per series that contains the CVE-2026-98432 (remote TCP UAF) fix.
# These builds are in Ubuntu's -proposed pocket at time of writing; move them
# into kernel_min_abi once promoted to -security.
#   jammy GA 5.15 -> 203, noble GA / jammy HWE 6.8 -> 149, resolute GA 7.0 -> 43
kernel_tcp_fix_abi() {
	case "$1" in
		5.15) echo 203 ;;
		6.8)  echo 149 ;;
		7.0)  echo 43 ;;
		*)    echo "" ;;
	esac
}

# Prints: ok | vulnerable | unknown   for the running kernel against the floor
# function named in $1 (kernel_min_abi or kernel_tcp_fix_abi)
_kernel_status_against() {
	local floor_fn="$1" running series abi floor
	running=$(uname -r)
	series=$(echo "$running" | sed -E 's/^([0-9]+\.[0-9]+)\..*$/\1/')
	abi=$(echo "$running" | sed -E 's/^[0-9]+\.[0-9]+\.[0-9]+-([0-9]+).*$/\1/')
	floor=$("$floor_fn" "$series")
	if [ -z "$floor" ] || ! [[ "$abi" =~ ^[0-9]+$ ]]; then
		echo unknown
	elif [ "$abi" -ge "$floor" ]; then
		echo ok
	else
		echo vulnerable
	fi
}

kernel_fragnesia_status() { _kernel_status_against kernel_min_abi; }
kernel_tcp_uaf_status()   { _kernel_status_against kernel_tcp_fix_abi; }

# ============================================================================
# SYSTEM UPGRADE
# ============================================================================
# Apply OS security updates (kernel included), apply the interim sysctl
# mitigation for CVE-2026-98432 (remote TCP use-after-free), and reboot if the
# kernel changed. Ubuntu's fixed kernels for CVE-2026-98432 are in -proposed
# but not yet -security; KERNEL_FROM_PROPOSED=yes installs them now.
#
# Environment overrides:
#   SYSTEM_REBOOT=no            Upgrade but never reboot
#   APPLY_TCP_MITIGATION=no     Skip the CVE-2026-98432 sysctl mitigation
#   KERNEL_FROM_PROPOSED=yes    Install the CVE-2026-98432 kernel from -proposed
#                               (kernel packages only, pinned) and require it afterwards
#   KERNEL_META_PACKAGE=...     Override the auto-detected kernel meta package,
#                               e.g. linux-image-generic-hwe-22.04

SYSTEM_REBOOT="${SYSTEM_REBOOT:-yes}"
APPLY_TCP_MITIGATION="${APPLY_TCP_MITIGATION:-yes}"
KERNEL_FROM_PROPOSED="${KERNEL_FROM_PROPOSED:-no}"
KERNEL_META_PACKAGE="${KERNEL_META_PACKAGE:-}"

# Work out which linux-image meta package tracks the running kernel.
detect_kernel_meta_package() {
	if [ -n "$KERNEL_META_PACKAGE" ]; then
		echo "$KERNEL_META_PACKAGE"
		return
	fi
	local running flavour series codename version
	running=$(uname -r)
	flavour="${running##*-}"
	series=$(echo "$running" | sed -E 's/^([0-9]+\.[0-9]+)\..*$/\1/')
	codename=$(lsb_release -cs 2>/dev/null)
	version=$(lsb_release -rs 2>/dev/null)
	if [ "$flavour" = "generic" ] && [ "$codename" = "jammy" ] && [ "$series" != "5.15" ]; then
		echo "linux-image-generic-hwe-${version}"
	else
		echo "linux-image-${flavour}"
	fi
}

# Install the kernel meta package from <codename>-proposed, with the pocket
# pinned to 100 so nothing else is ever pulled from it. Returns 0 if a new
# kernel was installed, 2 if already current, 1 on error.
install_kernel_from_proposed() {
	local codename meta headers before after
	codename=$(lsb_release -cs 2>/dev/null)
	if [ -z "$codename" ]; then
		echo_error "Cannot determine Ubuntu codename (lsb_release missing)"
		return 1
	fi
	meta=$(detect_kernel_meta_package)
	headers="${meta/linux-image-/linux-headers-}"
	echo_info "Installing ${meta} from ${codename}-proposed (CVE-2026-98432 fix)..."

	cat > /etc/apt/sources.list.d/veriscope-proposed-kernel.list <<EOF_SRC
# Added by veriscope scripts (KERNEL_FROM_PROPOSED=yes) for CVE-2026-98432.
# Pinned to priority 100 in /etc/apt/preferences.d/veriscope-proposed-kernel.
# Remove both files once Ubuntu promotes the fixed kernel to -security.
deb http://archive.ubuntu.com/ubuntu ${codename}-proposed main restricted
EOF_SRC
	cat > /etc/apt/preferences.d/veriscope-proposed-kernel <<EOF_PIN
Package: *
Pin: release a=${codename}-proposed
Pin-Priority: 100
EOF_PIN
	fix_apt_sources
	apt-get -y update
	before=$(ls -1 /boot/vmlinuz-* 2>/dev/null | sort -V | tail -n1)
	DEBIAN_FRONTEND=noninteractive apt-get -y -t "${codename}-proposed" install "$meta" "$headers" || return 1
	after=$(ls -1 /boot/vmlinuz-* 2>/dev/null | sort -V | tail -n1)
	if [ "$before" != "$after" ]; then
		echo_info "✓ Installed ${after##*/vmlinuz-} from ${codename}-proposed"
		return 0
	fi
	echo_info "✓ ${meta} already at the -proposed version (${after##*/vmlinuz-})"
	return 2
}

apply_tcp_mitigation() {
	echo_info "Applying CVE-2026-98432 sysctl mitigation (disable MPTCP and request migration)..."
	cat > /etc/sysctl.d/99-cve-2026-98432.conf <<'SYSCTL'
# Interim mitigation for CVE-2026-98432 (Linux IPv4 TCP use-after-free).
# Reduces the chance of triggering the race; does not fully close the bug.
# Managed by veriscope scripts/modules/system-updates.sh
net.mptcp.enabled = 0
net.ipv4.tcp_migrate_req = 0
SYSCTL
	sysctl --system >/dev/null
	echo_info "✓ net.mptcp.enabled=$(sysctl -n net.mptcp.enabled 2>/dev/null || echo n/a) net.ipv4.tcp_migrate_req=$(sysctl -n net.ipv4.tcp_migrate_req 2>/dev/null || echo n/a)"
}

upgrade_system() {
	local kernel_before
	kernel_before=$(uname -r)
	echo_info "Upgrading system packages (running kernel: ${kernel_before})..."

	fix_apt_sources
	apt-get -y update
	DEBIAN_FRONTEND=noninteractive apt-get -y \
		-o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
		dist-upgrade
	DEBIAN_FRONTEND=noninteractive apt-get -y autoremove

	local proposed_installed=no
	if [ "$KERNEL_FROM_PROPOSED" = "yes" ]; then
		# "Already current" is 2. Without the || a second run ends the whole script here.
		local result=0
		install_kernel_from_proposed || result=$?
		case $result in
			0) proposed_installed=yes ;;
			1) echo_error "Failed to install the kernel from -proposed"; return 1 ;;
		esac
	fi

	if [ "$APPLY_TCP_MITIGATION" = "yes" ]; then
		apply_tcp_mitigation
	fi

	local installed_kernel
	installed_kernel=$(ls -1 /boot/vmlinuz-* 2>/dev/null | sed 's#.*/vmlinuz-##' | sort -V | tail -n1)
	echo_info "Newest installed kernel: ${installed_kernel:-unknown}"

	if [ -f /var/run/reboot-required ] || [ "$proposed_installed" = "yes" ]; then
		if [ "$SYSTEM_REBOOT" = "yes" ]; then
			echo_warn "Reboot required to activate ${installed_kernel:-the new kernel}. Rebooting in 10 seconds (Ctrl-C to abort)..."
			sleep 10
			systemctl reboot
			return 0
		fi
		echo_warn "Reboot required but SYSTEM_REBOOT=no. Old kernel ${kernel_before} is still running."
		echo_warn "Until you reboot, CVE-2026-46300 (Fragnesia) remains exploitable on this host."
		return 0
	fi

	case "$(kernel_fragnesia_status)" in
		ok)
			echo_info "✓ Kernel $(uname -r) contains the CVE-2026-46300 (Fragnesia) fix; nothing to reboot"
			;;
		vulnerable)
			echo_error "Kernel $(uname -r) is below the CVE-2026-46300 fix and no newer kernel was installed."
			echo_error "Check that this host tracks the Ubuntu security pocket and see https://ubuntu.com/security/CVE-2026-46300"
			return 1
			;;
		unknown)
			echo_warn "⚠ Kernel $(uname -r) is an unknown series; cannot verify the CVE-2026-46300 fix"
			;;
	esac

	case "$(kernel_tcp_uaf_status)" in
		ok)
			echo_info "✓ Kernel $(uname -r) contains the CVE-2026-98432 (TCP UAF) fix"
			;;
		vulnerable)
			if [ "$KERNEL_FROM_PROPOSED" = "yes" ]; then
				echo_error "Kernel $(uname -r) is still below the CVE-2026-98432 fix after installing from -proposed. Check apt output and /boot."
				return 1
			fi
			echo_warn "⚠ Kernel $(uname -r) does not contain the CVE-2026-98432 (TCP UAF) fix."
			echo_warn "  Ubuntu has it in -proposed only. Re-run with KERNEL_FROM_PROPOSED=yes to install it now, or wait for promotion."
			;;
		unknown)
			echo_warn "⚠ Kernel $(uname -r) is an unknown series; cannot verify the CVE-2026-98432 fix"
			;;
	esac
	return 0
}
