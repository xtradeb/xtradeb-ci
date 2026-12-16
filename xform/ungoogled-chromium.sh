#!/bin/bash
# ungoogled-chromium.sh
#
# Requires-System-Setup: yes
#

timeout=60m

set -eu

top_dir=$(cd $(dirname $0) && cd .. && pwd)
. $top_dir/misc/functions.sh

setup=false
uc_tag=

for arg in "$@"
do
	case "$arg" in
		--rev=*) uc_tag=${arg#*=} ;;
		--setup) setup=true ;;
		-*) error "Unrecognized option \"$arg\"" ;;
		*)  error "Invalid argument \"$arg\"" ;;
	esac
done

base_dir=$PWD
xtradeb_ci_commit=$(get_git_commit_id $top_dir)

##
section 'Examine Chromium source'
##

chromium_dir=$(cd source && echo chromium-*/debian/control | cut -d/ -f1)
test -d source/$chromium_dir \
|| error 'Cannot find Chromium source tree in source/chromium-*/'

orig_tar_file=$(cd source && echo chromium_*.orig.tar.xz)
test -f source/$orig_tar_file \
|| error 'Cannot find Chromium source package .orig.tar.xz file'

deb_version=$(cd source/$chromium_dir && dpkg-parsechangelog -S Version)
orig_version=${deb_version%-*}

cat << END
Source tree: source/$chromium_dir/
Orig source: source/$orig_tar_file

 Package version: $deb_version
Upstream version: $orig_version

END

if $setup
then
	test $(id -u) -eq 0 \
	|| error 'The --setup action must run as root'

	##
	section 'Install Chromium build dependencies'
	##

	(cd /tmp && run_cmd mk-build-deps $base_dir/source/$chromium_dir/debian/control)
	echo ' '
	apt_get_install /tmp/chromium-build-deps_*_all.deb

	##
	section 'Install additional dependencies for init-pre-gen'
	##

	# Copied from $chromium_dir/debian/scripts/init-pre-gen.sh
	arch_list=$(sed -n 's/^Architecture: *// p' source/$chromium_dir/debian/control | head -n1)
	gcc_ver=$(apt-cache --no-all-versions show gcc | grep '^Depends:' | grep -Po ' gcc-\d\d ' | tr -cd 0-9)
	pkg_list=$(for arch in $arch_list; do echo libc6-dev-$arch-cross libgcc-$gcc_ver-dev-$arch-cross; done)

	apt_get_install $pkg_list

	section ''
	exit 0
fi

##
section 'Get ungoogled-chromium(-extended) Git tree'
## (source patches and scripts)
##

uc_repo=
uc_test_tag=${uc_tag:-$orig_version-1}
for uc_repo_test_url in \
	https://github.com/ungoogled-software/ungoogled-chromium/raw/refs/tags/$uc_test_tag/revision.txt \
	https://salsa.debian.org/chromium-team/ungoogled-chromium-extended/-/raw/$uc_test_tag/revision.txt
do
	if wget -O /dev/null -q $uc_repo_test_url
	then
		uc_repo=$(echo $uc_repo_test_url | cut -d/ -f1-5).git
		break
	fi
done

test -n "$uc_repo" \
|| error "Cannot find a repository with the \"$uc_test_tag\" tag"

test -d ungoogled-chromium \
|| run_cmd git clone --depth=50 $uc_repo ungoogled-chromium

check_git=

if [ -n "$uc_tag" ]
then
	git -C ungoogled-chromium show "$uc_tag" -- >/dev/null
else
	uc_tag=$(git -C ungoogled-chromium tag --list --sort=version:refname "$orig_version-*" | tail -n1)
	test -n "$uc_tag" || error "Cannot find matching tag for $orig_version"

	# Only do the strict Git check in the primary u-c repo
	[[ $uc_repo != */ungoogled-software/* ]] || check_git=check-git
fi

uc_subtag=${uc_tag##*-}
test "_$uc_subtag" != "_$uc_tag" \
|| uc_subtag=$(cat ungoogled-chromium/revision.txt)

echo ' '

echo "Using ungoogled-chromium tag \"$uc_tag\""
run_cmd git -C ungoogled-chromium switch -d $uc_tag

uc_commit=$(get_git_commit_id ungoogled-chromium)

echo ' '

##
section 'Get ungoogled-chromium-debian Git tree'
## (conversion framework)
##

test -d ungoogled-chromium-debian \
|| run_cmd git clone --depth=1 https://github.com/ungoogled-software/ungoogled-chromium-debian.git

test -f ungoogled-chromium-debian/convert/Makefile \
|| error 'Cannot find ungoogled-chromium-debian conversion framework'

ucd_commit=$(get_git_commit_id ungoogled-chromium-debian)
echo "HEAD: ${ucd_commit:0:8}"

echo ' '

##
section 'Transform chromium -> ungoogled-chromium'
##

rm -rf inner-work
mkdir  inner-work

SECURE_WRAP_RW_DIRS=$base_dir/inner-work

(cd inner-work && secure_wrap timeout -k 30s -v $timeout make -f ../ungoogled-chromium-debian/convert/Makefile \
	$check_git source-package \
	VERSION=$orig_version \
	ORIG_SOURCE=../source/$chromium_dir \
	ORIG_TARBALL=../source/$orig_tar_file \
	INIT_PRE_GEN=1 \
	UNGOOGLED=../ungoogled-chromium \
	DEBIAN_CONVERT=../ungoogled-chromium-debian/convert \
	ADD_VERSION_SUFFIX=.$uc_subtag \
	DISTRIBUTION=
)

uc_deb_version=$(sed -n 's/^Version: *// p' inner-work/ungoogled-chromium_*.dsc)
test -n "$uc_deb_version" \
|| error 'Could not determine version of new ungoogled-chromium package'

section ''
echo ' '

rm -rf output
mkdir output
mv inner-work/ungoogled-chromium_* output/

checksums=
tab='	'
for file in output/*
do
	size=$(stat -Lc '%s' $file)
	sum=$(sha256sum $file | awk '{print $1}')
	checksums+="$tab$sum $size $(basename $file)
"
done
checksums=${checksums:0:-1}  # strip final newline

hr='================================================================'
echo $hr
tee output/INFO << END
# XtraDeb source package artifact info
Source: ungoogled-chromium
Version: $uc_deb_version
Transform-Base-Source: chromium
Transform-Base-Version: $deb_version
Transform-Source-Refs:
	xtradeb-ci@$xtradeb_ci_commit
	ungoogled-chromium@$uc_commit # $uc_tag
	ungoogled-chromium-debian@$ucd_commit
Checksums-Sha256:
$checksums
END
echo $hr

echo ' '

run_cmd ls -Ll output

# end ungoogled-chromium.sh
