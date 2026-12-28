# Eject, unmount and mount external USB drives from the command line.
# Run "eject help" for usage. Works in Windows PowerShell 5.1 and PowerShell 7.
# It never forces: if a drive is in use, it says so and leaves the drive alone.
param(
    [Parameter(Position = 0)][string]$Command,
    [Parameter(Position = 1)][string]$Drive,
    # Internal: the steps that need administrator rights, run in an elevated copy of this script.
    [ValidateSet('', 'mount', 'unmount', 'reconnect')][string]$Worker = '',
    [string]$Items
)

$ErrorActionPreference = 'Stop'

if (-not ('EjectTool.Native' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
namespace EjectTool {
    public class Volume {
        public string Path;          // \\?\Volume{guid}\
        public int Disk;
        public Guid GptType;
        public List<string> Letters = new List<string>();
    }
    public static class Native {
        const string Cfg = "cfgmgr32.dll", K32 = "kernel32.dll";
        [DllImport(Cfg, CharSet = CharSet.Unicode)] static extern int CM_Locate_DevNodeW(out uint node, string id, uint flags);
        [DllImport(Cfg)] static extern int CM_Get_Parent(out uint parent, uint node, uint flags);
        [DllImport(Cfg, CharSet = CharSet.Unicode)] static extern int CM_Get_Device_IDW(uint node, StringBuilder buffer, int length, uint flags);
        [DllImport(Cfg)] static extern int CM_Get_DevNode_Status(out uint status, out uint problem, uint node, uint flags);
        [DllImport(Cfg)] static extern int CM_Get_DevNode_Registry_PropertyW(uint node, uint property, out uint type, out uint value, ref uint length, uint flags);
        [DllImport(Cfg, CharSet = CharSet.Unicode)] static extern int CM_Request_Device_EjectW(uint node, out int vetoType, StringBuilder vetoName, int length, uint flags);

        [DllImport(K32, CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr FindFirstVolumeW(StringBuilder name, int length);
        [DllImport(K32, CharSet = CharSet.Unicode, SetLastError = true)] static extern bool FindNextVolumeW(IntPtr find, StringBuilder name, int length);
        [DllImport(K32)] static extern bool FindVolumeClose(IntPtr find);
        [DllImport(K32, CharSet = CharSet.Unicode, SetLastError = true)] static extern bool GetVolumePathNamesForVolumeNameW(string volume, char[] names, int length, out int needed);
        [DllImport(K32, CharSet = CharSet.Unicode, SetLastError = true)] static extern bool GetVolumeInformationW(string root, StringBuilder label, int labelLength, IntPtr serial, IntPtr maxComponent, IntPtr flags, StringBuilder fs, int fsLength);
        [DllImport(K32, CharSet = CharSet.Unicode, SetLastError = true)] static extern bool SetVolumeMountPointW(string mountPoint, string volume);
        [DllImport(K32, CharSet = CharSet.Unicode, SetLastError = true)] static extern bool DeleteVolumeMountPointW(string mountPoint);
        [DllImport(K32, CharSet = CharSet.Unicode, SetLastError = true)] static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
        [DllImport(K32, SetLastError = true)] static extern bool DeviceIoControl(SafeFileHandle device, uint code, IntPtr input, int inputLength, byte[] output, int outputLength, out int returned, IntPtr overlapped);
        [DllImport(K32)] static extern uint SetErrorMode(uint mode);

        static SafeFileHandle Open(string volume, uint access) {
            return CreateFileW(volume.TrimEnd('\\'), access, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        }
        static bool Control(SafeFileHandle handle, uint code, byte[] output) {
            int returned;
            return DeviceIoControl(handle, code, IntPtr.Zero, 0, output, output == null ? 0 : output.Length, out returned, IntPtr.Zero);
        }

        public static bool Exists(string id) {
            uint node;
            return CM_Locate_DevNodeW(out node, id, 0) == 0;
        }
        public static string Parent(string id) {
            uint node, parent;
            if (CM_Locate_DevNodeW(out node, id, 0) != 0) return null;
            if (CM_Get_Parent(out parent, node, 0) != 0) return null;
            StringBuilder name = new StringBuilder(512);
            return CM_Get_Device_IDW(parent, name, name.Capacity, 0) == 0 ? name.ToString() : null;
        }
        // Device Manager problem code: 0 = fine, 47 = ejected but still plugged in, -1 = not connected.
        public static int Problem(string id) {
            uint node, status, problem;
            if (CM_Locate_DevNodeW(out node, id, 0) != 0) return -1;
            return CM_Get_DevNode_Status(out status, out problem, node, 0) == 0 ? (int)problem : -1;
        }
        public static bool IsRemovable(string id) {
            uint node, type, value, length = 4;
            if (CM_Locate_DevNodeW(out node, id, 0) != 0) return false;
            // 0x10 = CM_DRP_CAPABILITIES (the 1-based form), 0x4 = CM_DEVCAP_REMOVABLE
            return CM_Get_DevNode_Registry_PropertyW(node, 0x10, out type, out value, ref length, 0) == 0 && (value & 4) != 0;
        }
        // Returns 0 when ejected. Passing a veto buffer stops Windows showing its own popup.
        public static int Eject(string id, out int vetoType) {
            uint node;
            vetoType = 0;
            int result = CM_Locate_DevNodeW(out node, id, 0);
            if (result != 0) return result;
            StringBuilder name = new StringBuilder(512);
            return CM_Request_Device_EjectW(node, out vetoType, name, name.Capacity, 0);
        }

        public static List<Volume> Volumes() {
            List<Volume> found = new List<Volume>();
            StringBuilder name = new StringBuilder(260);
            IntPtr find = FindFirstVolumeW(name, name.Capacity);
            if (find == new IntPtr(-1)) return found;
            do {
                Volume v = new Volume();
                v.Path = name.ToString();
                using (SafeFileHandle h = Open(v.Path, 0)) {
                    byte[] number = new byte[12];
                    // IOCTL_STORAGE_GET_DEVICE_NUMBER; device type 7 = disk
                    if (h.IsInvalid || !Control(h, 0x2D1080, number) || BitConverter.ToInt32(number, 0) != 7) continue;
                    v.Disk = BitConverter.ToInt32(number, 4);
                    byte[] part = new byte[144];
                    // IOCTL_DISK_GET_PARTITION_INFO_EX; style 1 = GPT, type GUID at offset 32
                    if (Control(h, 0x70048, part) && BitConverter.ToInt32(part, 0) == 1) {
                        byte[] type = new byte[16];
                        Array.Copy(part, 32, type, 0, 16);
                        v.GptType = new Guid(type);
                    }
                }
                char[] names = new char[4096];
                int needed;
                if (GetVolumePathNamesForVolumeNameW(v.Path, names, names.Length, out needed))
                    foreach (string p in new string(names).Split(new char[] { '\0' }, StringSplitOptions.RemoveEmptyEntries))
                        if (p.Length == 3 && p[1] == ':') v.Letters.Add(p.Substring(0, 2));
                found.Add(v);
            } while (FindNextVolumeW(find, name, name.Capacity));
            FindVolumeClose(find);
            return found;
        }
        public static bool Describe(string volume, out string label, out string fs) {
            SetErrorMode(1); // no "insert a disk" popups
            StringBuilder l = new StringBuilder(261), f = new StringBuilder(261);
            bool ok = GetVolumeInformationW(volume, l, l.Capacity, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, f, f.Capacity);
            label = l.ToString(); fs = f.ToString();
            return ok;
        }
        // The lock fails while any file is open, so nothing is ever cut off mid-write.
        // Returns 0 when done, 1 when in use, 2 for any other failure.
        public static int Unmount(string volume, string letter) {
            using (SafeFileHandle h = Open(volume, 0xC0000000)) {
                if (h.IsInvalid) return 2;
                bool locked = false;
                for (int i = 0; i < 10 && !locked; i++) {
                    locked = Control(h, 0x90018, null); // FSCTL_LOCK_VOLUME
                    if (!locked) System.Threading.Thread.Sleep(300);
                }
                if (!locked) return 1;
                if (!Control(h, 0x90020, null)) return 2; // FSCTL_DISMOUNT_VOLUME
                return DeleteVolumeMountPointW(letter + "\\") ? 0 : 2;
            }
        }
        public static bool Mount(string volume, string letter) {
            return SetVolumeMountPointW(letter + "\\", volume);
        }
    }
}
'@
}

# EFI and recovery partitions, which should never be shown or given a letter.
$HiddenTypes = 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b', 'de94bba4-06d1-4d40-a16a-bfd50179d6ac'

# ---- Finding drives ---------------------------------------------------------

# The USB device to eject for a disk, or $null when the disk is not on USB.
function Get-EjectTarget([string]$DiskId) {
    $first = $null
    $id = [EjectTool.Native]::Parent($DiskId)
    while ($id) {
        if ($id -like 'USB\VID_*') {
            if (-not $first) { $first = $id }
            if ([EjectTool.Native]::IsRemovable($id)) { return $id }
        }
        elseif ($first) { break }
        $id = [EjectTool.Native]::Parent($id)
    }
    return $first
}

# True for a USB storage device that was ejected but is still plugged in. 47 is the normal
# state after an eject; 14 (restart needed) is what a failed reconnect can leave behind.
function Test-Ejected([string]$Id, [string]$Service) {
    $Id -like 'USB\VID_*' -and $Service -in 'UASPStor', 'USBSTOR' -and [EjectTool.Native]::Problem($Id) -in 47, 14
}

function New-Device([string]$Target, [bool]$Ejected) {
    [pscustomobject]@{
        Target = $Target; Ejected = $Ejected; Name = ''; Size = [double]0
        Letters = @(); Labels = @(); Mounted = @(); Unmounted = @(); DiskIds = @()
    }
}

# One entry per USB device, since ejecting a device ejects every disk on it.
# Uses WMI rather than Get-Disk, which can start services that hold drives open.
function Get-ExternalDevice {
    $devices = [ordered]@{}
    $volumes = $null
    foreach ($disk in Get-CimInstance Win32_DiskDrive | Sort-Object Index) {
        $target = Get-EjectTarget $disk.PNPDeviceID
        if (-not $target) { continue }
        if (-not $devices.Contains($target)) { $devices[$target] = New-Device $target $false }
        $d = $devices[$target]
        $model = $disk.Model -replace '\s+(SCSI Disk Device|USB Device)$', ''
        $d.Name = (@($d.Name, $model) | Where-Object { $_ } | Select-Object -Unique) -join ' + '
        $d.DiskIds += $disk.PNPDeviceID
        if (-not $disk.Size) { continue }
        $d.Size += $disk.Size

        if ($null -eq $volumes) { $volumes = [EjectTool.Native]::Volumes() }
        foreach ($v in $volumes) {
            if ($v.Disk -ne $disk.Index -or "$($v.GptType)" -in $HiddenTypes) { continue }
            $label = ''; $fs = ''
            [void][EjectTool.Native]::Describe($v.Path, [ref]$label, [ref]$fs)
            if ($label) { $d.Labels += $label }
            $guid = [regex]::Match($v.Path, '\{[0-9a-fA-F-]{36}\}').Value
            if ($v.Letters.Count) {
                foreach ($l in $v.Letters) { $d.Letters += $l; $d.Mounted += [pscustomobject]@{ Guid = $guid; Letter = $l } }
            }
            else { $d.Unmounted += [pscustomobject]@{ Guid = $guid; Letter = '' } }
        }
    }
    foreach ($e in Get-CimInstance Win32_PnPEntity -Filter "ConfigManagerErrorCode=47 OR ConfigManagerErrorCode=14") {
        if ($devices.Contains($e.DeviceID) -or -not (Test-Ejected $e.DeviceID $e.Service)) { continue }
        $d = New-Device $e.DeviceID $true
        # The name the drive reports itself, as Windows only offers a generic one by now.
        $own = (Get-PnpDeviceProperty -InstanceId $e.DeviceID -KeyName DEVPKEY_Device_BusReportedDeviceDesc -ErrorAction SilentlyContinue).Data
        $d.Name = if ($own) { $own } else { $e.Name }
        $devices[$e.DeviceID] = $d
    }
    # Never offer the drive Windows is running from.
    @($devices.Values | Where-Object { $_.Letters -notcontains $env:SystemDrive })
}

function Get-Status($d) {
    if ($d.Ejected) { 'ejected' }
    elseif (-not $d.Size) { 'not readable' }
    elseif ($d.Mounted -and $d.Unmounted) { 'part mounted' }
    elseif ($d.Mounted) { 'mounted' }
    elseif ($d.Unmounted) { 'unmounted' }
    else { 'no partition' }
}

function Get-FreeLetter {
    $used = [IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 2) }
    'EFGHIJKLMNOPQRSTUVWXYZ'.ToCharArray() | ForEach-Object { "${_}:" } | Where-Object { $_ -notin $used }
}

function Get-DisplayName($d) {
    if ($d.Letters) { "$($d.Letters -join ' ') ($($d.Name))" } else { $d.Name }
}

function Show-Device($devices) {
    Write-Host ''
    Write-Host ('  #  {0,-7}{1,-18} {2,-8} {3,-13} {4}' -f 'Drive', 'Name', 'Size', 'Status', 'Device') -ForegroundColor Cyan
    for ($i = 0; $i -lt $devices.Count; $i++) {
        $d = $devices[$i]
        $letters = if ($d.Letters) { $d.Letters -join ' ' } else { '--' }
        $label = if ($d.Labels) { $d.Labels -join ', ' } else { '--' }
        $size = if ($d.Size) { '{0:N0} GB' -f ($d.Size / 1e9) } else { '--' }
        Write-Host ('  {0}  {1,-7}{2,-18} {3,-8} {4,-13} {5}' -f ($i + 1), $letters, $label, $size, (Get-Status $d), $d.Name)
    }
    Write-Host ''
}

function Select-Device($devices, [string]$choice) {
    if ($choice -match '^[0-9]{1,3}$') {
        $n = [int]$choice
        if ($n -ge 1 -and $n -le $devices.Count) { return $devices[$n - 1] }
        return $null
    }
    $devices | Where-Object { $_.Letters -contains "${choice}:" } | Select-Object -First 1
}

# ---- Handling "in use" ------------------------------------------------------

function Show-Blocker($d) {
    $found = @()
    foreach ($l in $d.Letters) {
        try {
            $found += (New-Object -ComObject Shell.Application).Windows() |
                Where-Object { $_.LocationURL -like "file:///$l*" } |
                ForEach-Object { "File Explorer window: $($_.LocationName)" }
        } catch { }
        $pattern = '(^|[\s"=])' + [regex]::Escape($l) + '([\\/"\s]|$)'
        $found += Get-CimInstance Win32_Process |
            Where-Object { $_.ProcessId -ne $PID -and ($_.ExecutablePath -like "$l\*" -or $_.CommandLine -match $pattern) } |
            ForEach-Object { "$($_.Name) (process $($_.ProcessId))" }
    }
    if ($found) {
        Write-Host '  Possibly using it:'
        $found | Select-Object -Unique | ForEach-Object { Write-Host "    - $_" }
    }
    else {
        Write-Host '  No app was found using it. Check for files, or a terminal, open on the drive.'
    }
}

function Test-DiskService { (Get-Service vds -ErrorAction SilentlyContinue).Status -eq 'Running' }

# Runs an elevated PowerShell. Returns its exit code, or -1 when the prompt was declined.
function Start-Elevated([string[]]$Arguments) {
    Write-Host '  Approve the administrator prompt...'
    try {
        $all = @('-NoProfile', '-NonInteractive') + $Arguments
        return (Start-Process powershell.exe -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ArgumentList $all).ExitCode
    }
    catch { return -1 }
}

function Start-Worker([string]$Action, [string]$Data) {
    # Encoded so device IDs need no quoting on the command line.
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Data))
    Start-Elevated @('-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Worker', $Action, '-Items', $encoded)
}

function Stop-DiskService {
    $code = Start-Elevated @('-Command', '"Stop-Service -Name vds -ErrorAction Stop"')
    if ($code -eq 0) { return $true }
    Write-Host '  The service was not stopped.' -ForegroundColor Yellow
    return $false
}

# Explains a refusal and asks what to do. Returns $true to try again.
function Request-Retry($d, [string]$message) {
    Write-Host "  $message" -ForegroundColor Red
    Show-Blocker $d
    $service = Test-DiskService
    Write-Host ''
    Write-Host '  [R] Retry (after closing whatever is using it)'
    if ($service) { Write-Host '  [S] Stop the Windows Virtual Disk service, then retry (needs administrator)' }
    Write-Host '  [Enter] Cancel'
    $choice = "$(Read-Host '  Choose')".Trim()
    if ($choice -eq 'r') { return $true }
    if ($choice -eq 's' -and $service) { return (Stop-DiskService) }
    return $false
}

# ---- Actions: each returns $true on success ---------------------------------

function Invoke-Eject($d) {
    $vetoType = 0
    $code = [EjectTool.Native]::Eject($d.Target, [ref]$vetoType)
    [pscustomobject]@{ Ok = ($code -eq 0 -and $vetoType -eq 0); Code = $code; Veto = $vetoType }
}

function Test-DeviceGone($d) {
    foreach ($try in 1..20) {
        if (-not ($d.DiskIds | Where-Object { [EjectTool.Native]::Exists($_) })) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Get-VetoReason($result) {
    switch ($result.Veto) {
        3 { 'an app is blocking it.' }
        4 { 'a Windows service is blocking it.' }
        5 { 'something still has the drive open.' }
        6 { 'the device itself refused.' }
        7 { 'its driver refused.' }
        12 { 'your account is not allowed to eject it.' }
        default { "Windows gave no clear reason (code $($result.Code), type $($result.Veto))." }
    }
}

function Start-Eject($d) {
    $what = Get-DisplayName $d
    if ($d.Ejected) { Write-Host "  $what is already ejected and safe to unplug." -ForegroundColor Green; return $true }
    while ($true) {
        if (-not [EjectTool.Native]::Exists($d.Target)) {
            Write-Host "  $what is no longer connected." -ForegroundColor Yellow
            return $false
        }
        Write-Host "  Ejecting $what..."
        $result = Invoke-Eject $d
        if ($result.Ok) {
            if (Test-DeviceGone $d) {
                Write-Host "  Done. $what is safe to unplug." -ForegroundColor Green
                return $true
            }
            Write-Host '  Windows accepted the eject but still lists the drive. Do not unplug it yet.' -ForegroundColor Yellow
            return $false
        }
        if (Request-Retry $d "NOT ejected, do not unplug: $(Get-VetoReason $result)") { continue }
        Write-Host '  Cancelled. The drive is still connected; shut down the PC before unplugging it.' -ForegroundColor Yellow
        return $false
    }
}

function Start-Unmount($d, [string]$Letter) {
    $volumes = @($d.Mounted | Where-Object { -not $Letter -or $_.Letter -eq $Letter })
    if (-not $volumes) { Write-Host '  It has no mounted drive letter.' -ForegroundColor Yellow; return $false }
    while ($true) {
        Write-Host "  Unmounting $($volumes.Letter -join ' ')..."
        $code = Start-Worker 'unmount' (($volumes | ForEach-Object { "$($_.Guid)=$($_.Letter)" }) -join ',')
        if ($code -eq 0) {
            Write-Host "  Done. $($volumes.Letter -join ' ') is unmounted but still connected: eject it before unplugging." -ForegroundColor Green
            Write-Host "  It stays hidden on this PC, even after replugging, until you mount it again."
            return $true
        }
        if ($code -eq 10) {
            if (Request-Retry $d 'NOT unmounted: something still has the drive open.') { continue }
            Write-Host '  Cancelled.' -ForegroundColor Yellow
        }
        elseif ($code -eq -1) { Write-Host '  Cancelled: administrator approval is needed.' -ForegroundColor Yellow }
        else { Write-Host "  Windows could not unmount it (code $code)." -ForegroundColor Red }
        return $false
    }
}

function Start-Mount($d, [string]$Letter) {
    $volumes = @($d.Unmounted)
    if (-not $volumes) {
        $why = switch (Get-Status $d) {
            'mounted' { 'It is already mounted.' }
            'ejected' { "It is ejected. Use 'eject reconnect' first." }
            'not readable' { 'Windows cannot read this disk, so there is nothing to mount.' }
            default { 'It has no partition to mount.' }
        }
        Write-Host "  $why" -ForegroundColor Yellow
        return $false
    }
    $free = @(Get-FreeLetter)
    if ($Letter) {
        if ($Letter -notin $free) { Write-Host "  $Letter is already used or not allowed." -ForegroundColor Yellow; return $false }
        $free = @($Letter) + @($free | Where-Object { $_ -ne $Letter })
    }
    if ($free.Count -lt $volumes.Count) { Write-Host '  Not enough free drive letters.' -ForegroundColor Yellow; return $false }
    $pairs = for ($i = 0; $i -lt $volumes.Count; $i++) { "$($volumes[$i].Guid)=$($free[$i])" }
    $letters = $free[0..($volumes.Count - 1)] -join ' '
    Write-Host "  Mounting as $letters..."
    $code = Start-Worker 'mount' ($pairs -join ',')
    if ($code -eq 0) { Write-Host "  Done. The drive is mounted as $letters" -ForegroundColor Green; return $true }
    if ($code -eq -1) { Write-Host '  Cancelled: administrator approval is needed.' -ForegroundColor Yellow }
    else { Write-Host "  Windows could not mount it (code $code)." -ForegroundColor Red }
    return $false
}

# Undoes an eject. Not every USB port or enclosure allows it, so the result is checked.
function Start-Reconnect($d) {
    if (-not $d.Ejected) { Write-Host '  It is already connected.' -ForegroundColor Yellow; return $false }
    Write-Host "  Reconnecting $($d.Name)..."
    $code = Start-Worker 'reconnect' $d.Target
    if ($code -eq -1) { Write-Host '  Cancelled: administrator approval is needed.' -ForegroundColor Yellow; return $false }
    foreach ($try in 1..16) {
        if ([EjectTool.Native]::Problem($d.Target) -eq 0) {
            Write-Host '  Done. The drive is connected again.' -ForegroundColor Green
            return $true
        }
        Start-Sleep -Milliseconds 500
    }
    Write-Host "  Windows could not reconnect it (code $code). Unplug it and plug it back in." -ForegroundColor Yellow
    return $false
}

# ---- Elevated part ----------------------------------------------------------
# Exit codes: 0 done, 10 in use, 20 failed, 30 the request did not match an external drive, 40 restart needed.
function Invoke-Worker([string]$Action, [string]$Data) {
    if ($Action -eq 'reconnect') {
        $e = Get-CimInstance Win32_PnPEntity | Where-Object { $_.DeviceID -eq $Data }
        if (-not $e -or -not (Test-Ejected $e.DeviceID $e.Service)) { return 30 }
        # Both steps are needed. Restarting the device alone leaves it waiting for a restart of
        # the PC, and forgetting it alone does not bring it back on its USB port.
        $pnputil = "$env:SystemRoot\System32\pnputil.exe"
        & $pnputil /restart-device $Data | Out-Null
        foreach ($try in 1..8) {
            if ([EjectTool.Native]::Problem($Data) -eq 0) { return 0 }
            Start-Sleep -Milliseconds 500
        }
        & $pnputil /remove-device $Data | Out-Null
        $removed = $LASTEXITCODE
        & $pnputil /scan-devices | Out-Null
        if ($removed -eq 0 -and $LASTEXITCODE -eq 0) { return 0 }
        if ($removed -eq 3010) { return 40 }
        return 20
    }
    # Look the volumes up again rather than trusting the request.
    $devices = @(Get-ExternalDevice)
    foreach ($item in $Data -split ',') {
        if ($item -notmatch '^(\{[0-9a-fA-F-]{36}\})=([A-Z]:)$') { return 30 }
        $guid = $Matches[1]; $letter = $Matches[2]
        $path = "\\?\Volume$guid\"
        if ($Action -eq 'unmount') {
            if (-not ($devices.Mounted | Where-Object { $_.Guid -eq $guid -and $_.Letter -eq $letter })) { return 30 }
            $r = [EjectTool.Native]::Unmount($path, $letter)
            if ($r -eq 1) { return 10 }
            if ($r -ne 0) { return 20 }
        }
        else {
            if (-not ($devices.Unmounted | Where-Object { $_.Guid -eq $guid }) -or $letter -notin @(Get-FreeLetter)) { return 30 }
            if (-not [EjectTool.Native]::Mount($path, $letter)) { return 20 }
        }
    }
    return 0
}

# ---- Command line -----------------------------------------------------------

function Show-Help {
    Write-Host @'

  eject                 choose a drive, then what to do with it
  eject list            show external drives and their status
  eject E               safely eject E: so it can be unplugged
  eject unmount E       hide E: but keep the drive connected
  eject mount [F]       bring an unmounted drive back, as F: or the next free letter
  eject reconnect       undo an eject without replugging, where Windows allows it

  Only external USB drives are ever listed. Mount, unmount and reconnect ask for
  administrator approval.

'@
}

function Read-Action($d) {
    $actions = [ordered]@{}
    if ($d.Ejected) { $actions['c'] = 'Connect it again without replugging' }
    else {
        $actions['e'] = 'Eject, so it can be unplugged'
        if ($d.Mounted) { $actions['u'] = 'Unmount: hide it but keep it connected' }
        if ($d.Unmounted) { $actions['m'] = 'Mount: give it a drive letter' }
    }
    Write-Host "  $(Get-DisplayName $d)"
    foreach ($key in $actions.Keys) { Write-Host "  [$($key.ToUpper())] $($actions[$key])" }
    Write-Host '  [Enter] Back'
    $choice = "$(Read-Host '  Choose')".Trim().ToLower()
    if ($choice -and $actions.Contains($choice)) { return $choice }
    return ''
}

function Start-Menu {
    while ($true) {
        $devices = @(Get-ExternalDevice)
        if (-not $devices) { Write-Host '  No external USB drives are connected.'; return }
        Show-Device $devices
        $choice = "$(Read-Host '  Number or drive letter (Enter to quit)')".Trim().TrimEnd(':', '\')
        if (-not $choice -or $choice -eq 'q') { return }
        $picked = Select-Device $devices $choice
        if (-not $picked) { Write-Host "  '$choice' is not in the list." -ForegroundColor Yellow; continue }
        switch (Read-Action $picked) {
            'e' { [void](Start-Eject $picked) }
            'u' { [void](Start-Unmount $picked) }
            'm' { [void](Start-Mount $picked) }
            'c' { [void](Start-Reconnect $picked) }
        }
    }
}

# Picks the only match, or asks when there are several.
function Select-One($devices, [string]$none) {
    if (-not $devices) { Write-Host "  $none" -ForegroundColor Yellow; return $null }
    if ($devices.Count -eq 1) { return $devices[0] }
    Show-Device $devices
    Select-Device $devices "$(Read-Host '  Number (Enter to cancel)')".Trim()
}

function ConvertTo-Letter([string]$text) {
    if ($text.Trim() -match '^([A-Za-z]):?\\?$') { return $Matches[1].ToUpper() + ':' }
    return ''
}

# Returns the exit code: 0 on success, 1 otherwise.
function Invoke-Command2([string]$Name, [string]$Argument) {
    $letter = ConvertTo-Letter $Argument
    if ($Argument -and -not $letter) { Write-Host "  '$Argument' is not a drive letter." -ForegroundColor Yellow; return 1 }
    $ok = $false
    switch -Regex ($Name) {
        '^(help|-h|--help|/\?)$' { Show-Help; return 0 }
        '^list$' {
            $devices = @(Get-ExternalDevice)
            if ($devices) { Show-Device $devices } else { Write-Host '  No external USB drives are connected.' }
            return 0
        }
        '^mount$' {
            $d = Select-One @(Get-ExternalDevice | Where-Object { $_.Unmounted }) 'There is no unmounted external drive.'
            if ($d) { $ok = Start-Mount $d $letter }
            break
        }
        '^(reconnect|uneject)$' {
            $d = Select-One @(Get-ExternalDevice | Where-Object { $_.Ejected }) 'Windows no longer sees an ejected drive. Unplug it and plug it back in.'
            if ($d) { $ok = Start-Reconnect $d }
            break
        }
        '^(unmount|[A-Za-z]:?\\?)$' {
            $unmount = $Name -eq 'unmount'
            if (-not $unmount) { $letter = ConvertTo-Letter $Name }
            if (-not $letter) { Write-Host "  Say which drive, for example: eject unmount E" -ForegroundColor Yellow; break }
            $d = Select-Device @(Get-ExternalDevice) $letter.Substring(0, 1)
            if (-not $d) { Write-Host "  $letter is not an external USB drive. Run 'eject list' to see the choices." -ForegroundColor Yellow }
            elseif ($unmount) { $ok = Start-Unmount $d $letter }
            else { $ok = Start-Eject $d }
            break
        }
        default { Write-Host "  Unknown command '$Name'." -ForegroundColor Yellow; Show-Help }
    }
    if ($ok) { 0 } else { 1 }
}

# True when eject.cmd was double-clicked, so the window would close before the result is read.
function Test-DoubleClicked {
    try {
        $me = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"
        $cmd = Get-CimInstance Win32_Process -Filter "ProcessId=$($me.ParentProcessId)"
        $top = Get-CimInstance Win32_Process -Filter "ProcessId=$($cmd.ParentProcessId)"
        return $cmd.Name -eq 'cmd.exe' -and $cmd.CommandLine -like '*eject.cmd*' -and $top.Name -eq 'explorer.exe'
    }
    catch { return $false }
}

# Dot-sourcing loads the functions without running anything (used by the tests).
if ($MyInvocation.InvocationName -eq '.') { return }

# Do not hold the drive open ourselves by sitting in one of its folders.
Set-Location "$env:SystemDrive\"
[Environment]::CurrentDirectory = "$env:SystemDrive\"

if ($Worker) {
    try { exit (Invoke-Worker $Worker ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Items)))) }
    catch { exit 20 }
}
if ($Command) { exit (Invoke-Command2 $Command $Drive) }
Start-Menu
if (Test-DoubleClicked) { [void](Read-Host '  Press Enter to close') }
exit 0
