# Open components by the live volume GUID. Hold all ancestors against rename and
# reparse changes until the leaf has been checked. Never recursively create a path.
function Initialize-WhinsetDirectoryApi {
    if ('Whinset.WorkspaceDirectories' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace Whinset {
    public static class WorkspaceDirectories {
        const uint OPEN_EXISTING=3, DIRECTORY=16, REPARSE=1024;
        const uint OPEN_REPARSE_POINT=0x00200000, BACKUP_SEMANTICS=0x02000000;
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool GetVolumeNameForVolumeMountPoint(string root, StringBuilder volume, int length);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr sa, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool CreateDirectory(string path, IntPtr sa);
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int kind, out TagInfo info, uint size);
        [StructLayout(LayoutKind.Sequential)]
        struct TagInfo { public uint Attributes, Tag; }

        public static string Volume(string drive) {
            var name=new StringBuilder(100);
            if(!GetVolumeNameForVolumeMountPoint(drive,name,name.Capacity))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return name.ToString();
        }

        public static string Walk(string volume, string relative, bool apply) {
            var held=new List<SafeFileHandle>();
            string current=volume.TrimEnd('\\');
            bool created=false;
            try {
                foreach(string part in relative.Split('\\')) {
                    current+="\\"+part;
                    var handle=Open(current);
                    if(handle.IsInvalid) {
                        int code=Marshal.GetLastWin32Error();
                        handle.Dispose();
                        if(code!=2 && code!=3) throw new Win32Exception(code);
                        if(!apply) return "Create";
                        if(!CreateDirectory(current,IntPtr.Zero)) throw new Win32Exception(Marshal.GetLastWin32Error());
                        created=true;
                        handle=Open(current);
                        if(handle.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
                    }
                    held.Add(handle);
                    TagInfo info;
                    if(!GetFileInformationByHandleEx(handle,9,out info,8)) throw new Win32Exception(Marshal.GetLastWin32Error());
                    if((info.Attributes & (DIRECTORY|REPARSE)) != DIRECTORY) return "Conflict";
                }
                return created ? "Created" : "Exists";
            } finally {
                foreach(var handle in held) handle.Dispose();
            }
        }
        static SafeFileHandle Open(string path) {
            // FILE_READ_ATTRIBUTES and FILE_SHARE_READ, no link traversal.
            return CreateFile(path,128,1,IntPtr.Zero,OPEN_EXISTING,OPEN_REPARSE_POINT|BACKUP_SEMANTICS,IntPtr.Zero);
        }
    }
}
'@
}

function Get-WhinsetWorkspaceVolume {
    param([string]$Letter)
    if ($Letter -notmatch '\A[A-Z]\z' -or $Letter -eq 'C' -or ($Letter+':') -eq $env:SystemDrive) { throw 'System or invalid drive.' }
    Initialize-WhinsetDirectoryApi
    $root = $Letter+':\'
    $volume = [Whinset.WorkspaceDirectories]::Volume($root)
    foreach ($system in @($env:SystemDrive,'C:') | Select-Object -Unique) {
        if ($volume -eq [Whinset.WorkspaceDirectories]::Volume("$system\")) { throw 'System volume.' }
    }
    $drive=Get-Volume -DriveLetter $Letter -ErrorAction Stop
    $part=Get-Partition -DriveLetter $Letter -ErrorAction Stop
    $disk=Get-Disk -Number $part.DiskNumber -ErrorAction Stop
    if ($drive.DriveType -notin @('Removable','Fixed') -or $drive.FileSystem -notin @('NTFS','exFAT') -or
        $part.IsSystem -or $part.IsBoot -or $part.IsOffline -or $part.IsReadOnly -or $disk.IsOffline -or
        $disk.IsReadOnly -or !$drive.UniqueId -or !$disk.UniqueId -or $drive.Path -ine $volume) { throw 'Unsupported or offline volume.' }
    $identity=@($volume,[string]$drive.UniqueId,[string]$disk.UniqueId,[string]$part.Guid,[string]$part.Offset,[string]$drive.FileSystem)
    [pscustomobject]@{
        Drive=$root; VolumeId=(Get-WhinsetHashText (Get-WhinsetCanonicalJson $identity))
        FileSystem=[string]$drive.FileSystem; FreeGB=[Math]::Round($drive.SizeRemaining/1GB,1)
        Removable=($drive.DriveType -eq 'Removable' -or $disk.BusType -eq 'USB')
        Mount=$volume
    }
}

function Get-WhinsetWorkspaceDrives {
    foreach ($drive in [IO.DriveInfo]::GetDrives()) {
        if ($drive.DriveType -in @('Fixed','Removable') -and $drive.IsReady) {
            try { Get-WhinsetWorkspaceVolume $drive.Name.Substring(0,1) | Select-Object Drive,VolumeId,FileSystem,FreeGB,Removable }
            catch { Write-Verbose 'Excluded unsupported, inaccessible or system drive.' }
        }
    }
}
