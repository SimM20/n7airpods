# install.ps1 - run install.sh on Windows, through WSL 2, with usbipd-win handing the iPod to WSL.
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1                  build and install
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 --build-only     build only; touch nothing on the iPod
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 --restore-stock  put NanoApps' own resident back
#
# NanoApps (which builds and installs everything) runs on macOS and Linux only, so this script:
#   1. copies this folder into WSL (~/.n7airpods/src, with Linux line endings; NanoApps is checked out next to it
#      in ~/.n7airpods/src/.nanoapps, on the Linux disk, where it builds much faster than under /mnt/c)
#   2. finds the iPod in `usbipd list`, shares it (once, needs administrator rights) and attaches it to WSL,
#      re-attaching it by itself each time the iPod restarts
#   3. runs ./install.sh inside WSL with the same options, then gives the iPod back to Windows
#
# Needs: WSL 2 with a Linux distribution (wsl --install), and usbipd-win (winget install --exact dorssel.usbipd-win).
# Inside the distribution: git, python3 and make (sudo apt install git python3 make). NanoApps installs the rest.
#
# Options of this script (all others go to install.sh: --build-only, --restore-stock, --no-apple-art, --yes, ...):
#   --distro NAME   the WSL distribution to use (default: WSL's default one)
#   --busid ID      the iPod's bus id from `usbipd list`, when it is not found by itself
#   -h, --help      this text

function Say($msg)  { Write-Host "==> $msg" -ForegroundColor White }
function Note($msg) { Write-Host "    $msg" }
function Die($msg)  { Write-Host "error: $msg" -ForegroundColor Red; exit 1 }

# --- options ------------------------------------------------------------------------------------------------
$Distro = $null
$BusId = $null
$Pass = @()
$NeedIpod = $true
for ($i = 0; $i -lt $args.Count; $i++) {
    $a = [string]$args[$i]
    if ($a -eq '--distro') {
        if ($i + 1 -ge $args.Count) { Die '--distro needs a name' }
        $i++; $Distro = [string]$args[$i]
    } elseif ($a -eq '--busid') {
        if ($i + 1 -ge $args.Count) { Die '--busid needs an id' }
        $i++; $BusId = [string]$args[$i]
    } elseif ($a -eq '-h' -or $a -eq '--help') {
        Get-Content -LiteralPath $PSCommandPath -TotalCount 21 | ForEach-Object { $_ -replace '^# ?', '' }
        exit 0
    } else {
        if ($a -eq '--build-only') { $NeedIpod = $false }
        if ($a -eq '--nanoapps' -and $i + 1 -lt $args.Count -and [string]$args[$i + 1] -match '^[A-Za-z]:[\\/]') {
            Die '--nanoapps takes a path inside WSL (like ~/nanoapps), not a Windows path'
        }
        $Pass += $a
    }
}

# One argument for a Windows command line (the rules wsl.exe, like every C program, parses it back with).
function ConvertTo-Arg([string]$s) {
    if ($s -ne '' -and $s -notmatch '[\s"]') { return $s }
    $s = $s -replace '(\\*)"', '$1$1\"'
    $s = $s -replace '(\\+)$', '$1$1'
    return '"' + $s + '"'
}

# Run a bash script inside WSL and return its exit code. The script travels base64-encoded, so no quoting can
# change it on the way, and `source <(...)` leaves the console as its stdin: install.sh can still ask questions.
# wsl.exe is started straight on this console (not through PowerShell's pipeline), so its output shows live.
function Invoke-Wsl([string]$Script, [string[]]$ScriptArgs = @()) {
    # every script ends in `exit $?` (its last command's status), so reaching the 99 means it never ran
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((($Script -replace "`r", '') + "`n" + 'exit $?' + "`n")))
    $argv = @()
    if ($Distro) { $argv += '-d', $Distro }
    $argv += '-e', 'bash', '-c', "source <(echo $b64 | base64 -d); exit 99", 'n7airpods'
    $argv += $ScriptArgs
    $psi = New-Object Diagnostics.ProcessStartInfo 'wsl.exe'
    $psi.Arguments = ($argv | ForEach-Object { ConvertTo-Arg $_ }) -join ' '
    $psi.UseShellExecute = $false
    $p = [Diagnostics.Process]::Start($psi)
    $p.WaitForExit()
    return $p.ExitCode
}

# --- WSL ----------------------------------------------------------------------------------------------------
if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) { Die 'WSL is not available on this Windows.' }
if ($Distro) { & wsl.exe -d $Distro -e true *>$null } else { & wsl.exe -e true *>$null }
if ($LASTEXITCODE -ne 0) {
    if ($Distro) { Die "WSL could not start the distribution '$Distro'. See: wsl --list --verbose" }
    Die "WSL has no Linux distribution yet. Run 'wsl --install' (in an administrator PowerShell), restart Windows,
       open Ubuntu once to create your user, then run this script again."
}

Say 'Copying this folder into WSL (~/.n7airpods/src)'
$stage = @'
set -e
case "$(uname -r)" in
    *[Ww][Ss][Ll]2*) ;;
    *) echo "error: this distribution runs on WSL 1; usbipd needs WSL 2 (wsl --set-version <name> 2)" >&2; exit 3 ;;
esac
src="$(wslpath -a "$1")"
dst="$HOME/.n7airpods/src"
mkdir -p "$dst"
# a fresh copy every run, but keep the NanoApps checkouts (and what they built)
find "$dst" -mindepth 1 -maxdepth 1 ! -name .nanoapps ! -name .nanoapps-stock -exec rm -rf {} +
tar -C "$src" --exclude=.git --exclude=.nanoapps --exclude=.nanoapps-stock --exclude=build --exclude=tooling \
    --exclude=research -cf - . | tar -C "$dst" -xf -
# a Windows checkout has CRLF line endings, which bash, make and git apply do not accept
grep -rIlZ $'\r' "$dst" --exclude-dir=.nanoapps --exclude-dir=.nanoapps-stock | xargs -0 -r sed -i 's/\r$//'
chmod +x "$dst/install.sh"
missing=""
for t in git python3 make; do command -v "$t" >/dev/null 2>&1 || missing="$missing $t"; done
if [ -n "$missing" ]; then
    echo "error: missing inside WSL:$missing. Install them with: sudo apt install$missing" >&2
    exit 4
fi
'@
if ((Invoke-Wsl $stage @($PSScriptRoot)) -ne 0) { exit 1 }
Note 'copied'

# --- the iPod -----------------------------------------------------------------------------------------------
$attach = $null
$ipod = $null
if ($NeedIpod) {
    # a window opened before usbipd was installed may not have it on PATH yet
    $Usbipd = (Get-Command usbipd -ErrorAction SilentlyContinue).Source
    if (-not $Usbipd -and (Test-Path "$env:ProgramFiles\usbipd-win\usbipd.exe")) { $Usbipd = "$env:ProgramFiles\usbipd-win\usbipd.exe" }
    if (-not $Usbipd) {
        Die "usbipd-win is needed to hand the iPod to WSL. Install it with:
       winget install --exact dorssel.usbipd-win
       then open a new PowerShell window and run this script again. (--build-only works without it.)"
    }

    # usbipd list:  BUSID  VID:PID    DEVICE                                     STATE
    #               2-3    05ac:1267  Apple Mobile Device USB Driver, USB Ma...  Not shared
    $rows = @()
    foreach ($line in (& $Usbipd list)) {
        if ($line -match '^\s*(\d+-[\d.]+)\s+([0-9A-Fa-f]{4}):([0-9A-Fa-f]{4})\s+(.+?)\s{2,}(\S.*?)\s*$') {
            $rows += [pscustomobject]@{ BusId = $Matches[1]; Vid = $Matches[2].ToLower(); Pid = $Matches[3].ToLower()
                                        Device = $Matches[4]; State = $Matches[5] }
        }
    }
    if ($BusId) {
        $ipod = @($rows | Where-Object { $_.BusId -eq $BusId })
        if ($ipod.Count -eq 0) { Die "no USB device with bus id $BusId in 'usbipd list'" }
    } else {
        $apple = @($rows | Where-Object { $_.Vid -eq '05ac' })
        $ipod = @($apple | Where-Object { $_.Device -match 'iPod' -or $_.Pid -eq '1267' })   # 05ac:1267: iPod nano 7G
        if ($ipod.Count -eq 0 -and $apple.Count -eq 1) { $ipod = $apple }
        if ($ipod.Count -eq 0) {
            Die "no iPod found. Connect it by USB (a direct port, not a hub), wake it, and close iTunes / Apple Devices.
       If 'usbipd list' shows it, pass its bus id: --busid <BUSID>"
        }
        if ($ipod.Count -gt 1) {
            $list = ($ipod | ForEach-Object { "$($_.BusId)  $($_.Vid):$($_.Pid)  $($_.Device)" }) -join "`n       "
            Die "more than one device could be the iPod; pick one with --busid:`n       $list"
        }
    }
    $ipod = $ipod[0]
    Note "iPod: bus id $($ipod.BusId) ($($ipod.Vid):$($ipod.Pid), $($ipod.State))"

    if ($ipod.State -match '^Not shared') {
        Say 'Sharing the iPod with WSL (only the first time; Windows asks for administrator rights)'
        $p = Start-Process $Usbipd -ArgumentList @('bind', '--busid', $ipod.BusId) -Verb RunAs -Wait -PassThru
        if (-not $p -or $p.ExitCode -ne 0) {
            Die "usbipd bind failed. Try it in an administrator PowerShell: usbipd bind --busid $($ipod.BusId) --force"
        }
    }

    Say 'Attaching the iPod to WSL'
    $log = Join-Path $env:TEMP 'n7airpods-usbipd.log'
    # --auto-attach keeps running and attaches the iPod again each time it restarts and comes back on USB
    $attach = Start-Process $Usbipd -ArgumentList @('attach', '--wsl', '--busid', $ipod.BusId, '--auto-attach') `
                  -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError "$log.err"
}

$code = 0
try {
    if ($attach) {
        $wait = @'
for i in $(seq 1 30); do
    lsblk -dno MODEL 2>/dev/null | grep -qi ipod && exit 0
    sleep 1
done
if grep -qsx 05ac /sys/bus/usb/devices/*/idVendor; then
    echo "error: the iPod reached WSL over USB, but no disk showed up for it, so this WSL kernel lacks USB" >&2
    echo "       storage support. Update WSL (wsl --update) and try again." >&2
else
    echo "error: the iPod did not show up in WSL." >&2
fi
exit 1
'@
        if ((Invoke-Wsl $wait) -ne 0) {
            if ($attach.HasExited) { Note "usbipd attach stopped: $(Get-Content -Raw "$log.err" -ErrorAction SilentlyContinue)" }
            Note "usbipd's own log: $log"
            $code = 1
        } else {
            Note 'the iPod is in WSL'
        }
    }

    if ($code -eq 0) {
        Say 'Running install.sh inside WSL'
        $code = Invoke-Wsl 'cd "$HOME/.n7airpods/src" && ./install.sh "$@"' $Pass
    }
} finally {
    if ($attach) {
        if (-not $attach.HasExited) { Stop-Process -Id $attach.Id -Force -ErrorAction SilentlyContinue }
        & $Usbipd detach --busid $ipod.BusId *>$null
        Note 'gave the iPod back to Windows'
    }
}
exit $code
