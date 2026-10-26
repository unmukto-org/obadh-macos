import Foundation

/// The command the installer runs as root to install the package it carries.
///
/// The installer checks the package before asking for a password, but that check
/// only spares the user a prompt for something that would fail. It cannot authorize
/// anything: the installer may be running from a folder its user can write to, and
/// while the prompt is up another process of that user could replace the package.
/// So the root side takes the package in itself and verifies what it took in, the
/// way Obadh Updater's root step does, and installs exactly that copy.
///
/// It is a shell script using only system tools, not this executable run as root:
/// the installer can be run from a user-writable copy, and running such a binary as
/// root would be the same hole by another door. The policy matches
/// `PackageVerifier`'s, check for check, and like it fails closed: a tool that
/// fails or does not finish in time, an output line that is not exactly as expected,
/// or a missing field ends the install before anything is changed. Every tool runs
/// under a supervisor that enforces its time limit (`bounded`).
///
/// One difference: there is no "newer than installed" rule, since the installer is
/// also how a user deliberately reinstalls or goes back to an earlier version. The
/// package must instead be exactly the version this installer is, so a swapped-in
/// package can never be another release.
enum PrivilegedInstallScript {
    /// Exit statuses, matching `RootInstall.Outcome` where they mean the same.
    enum Status: Int32 {
        case untrustedLocation = 66
        case copyFailed = 67
        case rejected = 68
        case installerFailed = 69
        /// The installer reported a failure, but this version is in place and its
        /// code verifies: a late step failed after the payload was written.
        case installedWithWarnings = 71
        /// The installer did not finish in time. What is installed is unknown: the
        /// transaction may still complete after the tool was stopped.
        case installerTimedOut = 73
        /// A tool the script needs to enforce its time limits is missing. Nothing
        /// was changed.
        case missingTool = 74
    }

    /// Whether the package must be signed by this team and notarized. Decided when
    /// the installer is built, never at run time: a check of the installer's own
    /// files on disk could be fooled by replacing them while it runs. Only
    /// `scripts/package.sh --local`, which builds a development installer carrying
    /// an unsigned package, sets `OBADH_DEVELOPMENT_INSTALLER`.
    #if OBADH_DEVELOPMENT_INSTALLER
    static let requiresSignature = false
    #else
    static let requiresSignature = true
    #endif

    /// The whole command, quoted for `/bin/sh`. The environment is replaced with a
    /// fixed one before anything runs, and the machine-wide install lock is held for
    /// the rest of it (`lockf -k`, so the lock file, shared with Obadh Updater's
    /// `flock`, is never unlinked).
    static func command(package: String, version: String) -> String {
        let quote = Administrator.quotedForShell
        return [
            "umask 077;",
            "exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8",
            "/usr/bin/lockf -k -t 900", quote(ReleaseIdentity.installLockPath),
            "/bin/sh -c", quote(functions + body), "obadh-install",
            quote(package), quote(version), requiresSignature ? "1" : "0",
        ].joined(separator: " ")
    }

    /// `bounded`, `fail` and `verify_package PACKAGE WORKDIR VERSION REQUIRE_SIGNATURE`.
    /// Kept apart from the body so the tests run exactly these.
    static let functions = #"""
        fail() { echo "$2" >&2; exit "$1"; }

        # bounded SECONDS OUTPUT COMMAND...: runs COMMAND with its standard output and
        # error in the file OUTPUT, and returns its status, or 124 if it ran out of
        # time, or 125 if the supervision itself did not report. Sets $expired to 0
        # (finished), 1 (stopped at the limit) or unknown (no valid report): callers
        # that must know whether a command is still running test that, never the
        # status, since a command can exit 124 or 125 by itself.
        #
        # A supervisor stays in control the whole time, so the limit holds whatever
        # the command does with signals. It runs COMMAND in a process group of its
        # own (or not at all, if that fails) and polls it. At the deadline it sends
        # SIGKILL, which cannot be caught or ignored, to that group and to COMMAND
        # itself by process ID, so a command that moved itself to another group is
        # stopped too; then it reaps it. It reaps COMMAND only after signalling, so
        # the IDs it signals are still reserved and no other process can be hit. It
        # writes nothing to disk to do this. Its outcome comes back on its own
        # standard output, a pipe COMMAND does not hold: "exit N" or "timeout".
        #
        # Output goes to a file, never a pipe, so nothing COMMAND leaves running can
        # hold this script up. One limit: a process COMMAND starts that leaves the
        # group escapes the kill; it holds no pipe of this script's, and the system
        # tools run here are not known to do it.
        #
        # The supervisor is perl's fork, setpgrp, waitpid and kill. Without
        # /usr/bin/perl the install stops here, before anything is changed.
        SUPERVISOR='use POSIX ":sys_wait_h";
            my ($limit, $output) = splice(@ARGV, 0, 2);
            $| = 1;
            my $pid = fork;
            exit 1 unless defined $pid;
            if ($pid == 0) {
                setpgrp(0, 0) or POSIX::_exit(126);
                open(STDIN, "<", "/dev/null") or POSIX::_exit(126);
                open(STDOUT, ">", $output) or POSIX::_exit(126);
                open(STDERR, ">&", \*STDOUT) or POSIX::_exit(126);
                exec { $ARGV[0] } @ARGV;
                POSIX::_exit(126);
            }
            my $deadline = time + $limit;
            while (1) {
                if (waitpid($pid, WNOHANG) == $pid) {
                    print "exit ", (($? & 127) ? 128 + ($? & 127) : ($? >> 8)), "\n";
                    exit 0;
                }
                if (time >= $deadline) {
                    kill("KILL", -$pid);
                    kill("KILL", $pid);
                    waitpid($pid, 0);
                    print "timeout\n";
                    exit 0;
                }
                select(undef, undef, undef, 0.1);
            }'

        bounded() {
            limit=$1 output=$2; shift 2
            [ -x /usr/bin/perl ] || fail 74 "This Mac has no /usr/bin/perl, which time-limits each step of the install. Nothing was changed."
            outcome=$(/usr/bin/perl -e "$SUPERVISOR" "$limit" "$output" "$@" 2>/dev/null) || outcome=''
            case $outcome in
                timeout) expired=1; return 124 ;;
                "exit "*)
                    code=${outcome#exit }
                    case $code in ''|*[!0-9]*) ;; *) [ "$code" -le 255 ] && { expired=0; return "$code"; } ;; esac
                    ;;
            esac
            expired=unknown
            return 125
        }

        # What a bounded command wrote, at most 64 KiB of it.
        written() { /usr/bin/head -c 65536 "$1"; }

        verify_package() {
            pkg=$1 work=$2 expected=$3 require=$4
            out=$work/output
            if [ "$require" = 1 ]; then
                bounded 60 "$out" /usr/sbin/pkgutil --check-signature "$pkg" || fail 68 "The package's signature is not valid."
                sig=$(written "$out")
                printf '%s\n' "$sig" | /usr/bin/grep -Fqx '   Status: signed by a developer certificate issued by Apple for distribution' \
                    || fail 68 "The package is not signed for distribution."
                printf '%s\n' "$sig" | /usr/bin/grep -Fqx '   Notarization: trusted by the Apple notary service' \
                    || fail 68 "The package is not notarized by Apple."
                chain=$(printf '%s\n' "$sig" | /usr/bin/grep -E '^    [0-9]+\. ')
                [ "$(printf '%s\n' "$chain" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" = 3 ] \
                    || fail 68 "The signature does not chain through Developer ID to Apple's root."
                printf '%s\n' "$chain" | /usr/bin/sed -n 1p | /usr/bin/grep -Eqx '    1\. Developer ID Installer: [^()]+ \(TEAM\)' \
                    || fail 68 "The package is not signed by team TEAM."
                [ "$(printf '%s\n' "$chain" | /usr/bin/sed -n 2p)" = '    2. Developer ID Certification Authority' ] \
                    || fail 68 "The signature does not chain through Developer ID."
                [ "$(printf '%s\n' "$chain" | /usr/bin/sed -n 3p)" = '    3. Apple Root CA' ] \
                    || fail 68 "The signature does not chain to Apple's root."
                bounded 120 "$out" /usr/sbin/spctl --assess --type install -vv "$pkg" || fail 68 "Gatekeeper rejects the package."
                gk=$(written "$out")
                printf '%s\n' "$gk" | /usr/bin/grep -Fqx "$pkg: accepted" || fail 68 "Gatekeeper does not accept the package."
                printf '%s\n' "$gk" | /usr/bin/grep -Fqx 'source=Notarized Developer ID' \
                    || fail 68 "Gatekeeper does not see notarized Developer ID software."
                printf '%s\n' "$gk" | /usr/bin/grep -Eqx 'origin=Developer ID Installer: [^()]+ \(TEAM\)' \
                    || fail 68 "Gatekeeper reports another origin."
            fi
            bounded 120 "$out" /usr/sbin/pkgutil --expand "$pkg" "$work/expanded" || fail 68 "The package could not be opened."
            info=$work/expanded/PackageInfo
            [ -f "$info" ] && [ ! -L "$info" ] || fail 68 "The package has no PackageInfo; it is not a component package."
            field() { bounded 10 "$out" /usr/bin/xmllint --nonet --xpath "string($1)" "$info" && written "$out"; }
            [ "$(field '/pkg-info/@identifier')" = 'PACKAGE_ID' ] || fail 68 "The package is not PACKAGE_ID."
            [ "$(field '/pkg-info/@install-location')" = 'INSTALL_DIRECTORY' ] || fail 68 "The package installs elsewhere."
            [ "$(field '/pkg-info/@auth')" = root ] && [ "$(field '/pkg-info/@relocatable')" = false ] \
                || fail 68 "The package is not a fixed-location root install."
            [ "$(field '/pkg-info/@version')" = "$expected" ] || fail 68 "The package is not version $expected."
            [ "$(field 'count(/pkg-info/bundle[@path="./Obadh.app"])')" = 1 ] \
                && [ "$(field '/pkg-info/bundle[@path="./Obadh.app"]/@id')" = 'BUNDLE_ID' ] \
                || fail 68 "The package does not carry the Obadh input method."
            [ "$(field '/pkg-info/bundle[@path="./Obadh.app"]/@CFBundleShortVersionString')" = "$expected" ] \
                || fail 68 "The input method inside is not version $expected."
            [ "$(field 'count(/pkg-info/bundle[@path!="./Obadh.app" and not(starts-with(@path, "./Obadh.app/"))])')" = 0 ] \
                || fail 68 "The package carries bundles outside the input method."
        }

        """#
        .replacingOccurrences(of: "TEAM", with: ReleaseIdentity.teamIdentifier)
        .replacingOccurrences(of: "PACKAGE_ID", with: ReleaseIdentity.packageIdentifier)
        .replacingOccurrences(of: "BUNDLE_ID", with: ReleaseIdentity.inputMethodBundleIdentifier)
        .replacingOccurrences(of: "INSTALL_DIRECTORY", with: ReleaseIdentity.installDirectory)

    /// Arguments: the package as the installer found it, the version it must be,
    /// and whether it must be signed.
    private static let body = #"""
        set -eu
        src=$1 expected=$2 require=$3
        installed_app='INPUT_METHOD_PATH'

        # Root's own home is the work area: root-owned, closed to everyone else, and
        # so is every directory above it. A temporary folder inherited from the user
        # could be renamed out from under root.
        for dir in / /private /private/var /private/var/root; do
            [ ! -L "$dir" ] && [ "$(/usr/bin/stat -f %u "$dir")" = 0 ] \
                && [ -z "$(/usr/bin/find "$dir" -maxdepth 0 -perm +022)" ] \
                || fail 66 "$dir is not root's alone."
        done
        work=$(/usr/bin/mktemp -d /private/var/root/org.unmukto.obadh.install.XXXXXXXX) || fail 67 "No work directory."
        trap '/bin/rm -rf "$work"' EXIT
        out=$work/output

        # -RP copies a link, a FIFO or a directory as itself instead of following or
        # reading it, so what lands here is refused below rather than blocking.
        bounded 60 "$out" /bin/cp -RP "$src" "$work/Obadh.pkg" || fail 67 "The package could not be copied."
        pkg=$work/Obadh.pkg
        [ -f "$pkg" ] && [ ! -L "$pkg" ] || fail 67 "The package is not a regular file."
        size=$(/usr/bin/stat -f %z "$pkg")
        [ "$size" -gt 0 ] && [ "$size" -le 67108864 ] || fail 67 "The package is $size bytes."

        verify_package "$pkg" "$work" "$expected" "$require"

        status=0
        bounded 900 "$work/installer.log" /usr/sbin/installer -pkg "$pkg" -target / || status=$?
        [ "$status" = 0 ] && exit 0
        # Stopped at its limit, or supervision did not report: either way the
        # transaction may still be running, so nothing is reconciled.
        [ "$expired" != 0 ] && fail 73 "The installer did not finish in time. Obadh may be partly installed; run Install Obadh again."

        # The installer failed. A late step can fail after the payload is written,
        # so what is on disk decides: this version, with code that verifies, is
        # installed.
        version=''
        bounded 10 "$out" /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed_app/Contents/Info.plist" \
            && version=$(written "$out")
        if [ "$version" = "$expected" ]; then
            if [ "$require" = 1 ]; then
                bounded 120 "$out" /usr/bin/codesign --verify --strict --deep -R='INSTALLED_REQUIREMENT' "$installed_app" \
                    && fail 71 "Obadh $expected is installed, but the installer reported a problem."
            else
                bounded 120 "$out" /usr/bin/codesign --verify --strict --deep "$installed_app" \
                    && fail 71 "Obadh $expected is installed, but the installer reported a problem."
            fi
        fi
        fail 69 "The installer failed: $(/usr/bin/tail -n 3 "$work/installer.log" | /usr/bin/tr '\n' ' ')"
        """#
        .replacingOccurrences(of: "INPUT_METHOD_PATH", with: ReleaseIdentity.inputMethodPath)
        .replacingOccurrences(of: "INSTALLED_REQUIREMENT", with: ReleaseIdentity.installedRequirement)
}
