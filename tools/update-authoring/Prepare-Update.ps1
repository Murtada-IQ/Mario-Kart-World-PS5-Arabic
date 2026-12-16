[CmdletBinding()]
param([string]$EbootPath, [string]$OutputFolder)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Get-HexHash([byte[]]$Bytes) {
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($algorithm.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $algorithm.Dispose() }
}
function From-Hex([string]$Hex) {
    if (($Hex.Length % 2) -ne 0 -or $Hex -notmatch '^[0-9a-fA-F]*$') { throw 'Invalid patch byte encoding.' }
    $bytes = New-Object byte[] ($Hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16) }
    return ,$bytes
}
function Check-Asset([string]$Root, $Item) {
    $path = Join-Path $Root ([string]$Item.path)
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing output: $($Item.path)" }
    if ((Get-Item -LiteralPath $path).Length -ne [long]$Item.size) { throw "Wrong output size: $($Item.path)" }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Item.sha256) { throw "Wrong output hash: $($Item.path)" }
}

$temp = $null
try {
    $spec = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'runtime-patch.json') -Raw | ConvertFrom-Json
    $assets = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'assets-index.json') -Raw | ConvertFrom-Json)
    if (!$OutputFolder) { $OutputFolder = Join-Path $PSScriptRoot 'MKW_AR_Update_Files' }
    $OutputFolder = [IO.Path]::GetFullPath($OutputFolder)
    if (!$EbootPath) {
        Add-Type -AssemblyName System.Windows.Forms
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Choose the ORIGINAL extracted Mario Kart World eboot.bin'
        $dialog.Filter = 'PS5 executable (eboot.bin)|eboot.bin|All files (*.*)|*.*'
        if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { throw 'Cancelled. No output was written.' }
        $EbootPath = $dialog.FileName
        $dialog.Dispose()
    }
    $EbootPath = (Resolve-Path -LiteralPath $EbootPath).Path
    Write-Host 'Checking the original runtime...'
    if ((Get-Item -LiteralPath $EbootPath).Length -ne [long]$spec.file_size) { throw 'This eboot.bin is not the supported runtime (wrong size).' }
    $bytes = [IO.File]::ReadAllBytes($EbootPath)
    if ((Get-HexHash $bytes) -ne $spec.input_sha256) { throw 'Unsupported eboot.bin. The original file was left untouched.' }
    foreach ($edit in $spec.edits) {
        $before = From-Hex $edit.before
        $after = From-Hex $edit.after
        $offset = [long]$edit.offset
        if ($before.Length -ne $after.Length -or $offset -lt 0 -or $offset + $before.Length -gt $bytes.Length) { throw 'Invalid patch range.' }
        for ($i = 0; $i -lt $before.Length; $i++) {
            if ($bytes[$offset + $i] -ne $before[$i]) { throw 'The runtime does not match the patch preimage.' }
        }
        [Array]::Copy($after, 0, $bytes, $offset, $after.Length)
    }
    if ((Get-HexHash $bytes) -ne $spec.output_sha256) { throw 'Patched runtime hash mismatch.' }
    if (Test-Path -LiteralPath $OutputFolder) {
        Check-Asset $OutputFolder ([pscustomobject]@{path='eboot.bin';size=$spec.file_size;sha256=$spec.output_sha256})
        foreach ($asset in $assets) { Check-Asset $OutputFolder $asset }
        Write-Host "Already prepared and verified: $OutputFolder"
        exit 0
    }
    $parent = Split-Path -Parent $OutputFolder
    if (!(Test-Path -LiteralPath $parent -PathType Container)) { throw 'The output parent folder does not exist.' }
    $temp = Join-Path $parent ('.mkw-ar-preparing-' + [Guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($temp) | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $temp 'eboot.bin'), $bytes)
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Assets') -Destination (Join-Path $temp 'ar_pc') -Recurse
    Check-Asset $temp ([pscustomobject]@{path='eboot.bin';size=$spec.file_size;sha256=$spec.output_sha256})
    foreach ($asset in $assets) { Check-Asset $temp $asset }
    Move-Item -LiteralPath $temp -Destination $OutputFolder
    $temp = $null
    Write-Host ''
    Write-Host 'Prepared and verified. The original executable was not changed.' -ForegroundColor Green
    Write-Host "Update source folder: $OutputFolder"
    Write-Host 'This is an experimental authoring kit, not an installable update PKG.'
    Write-Host 'The new runtime activation still needs a PS5 test.' -ForegroundColor Yellow
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
} finally {
    if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
