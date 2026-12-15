$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.IO.Compression.FileSystem
$dialog = New-Object Windows.Forms.FolderBrowserDialog
$dialog.Description = 'اختر مجلد game المفكوك الذي يحتوي base و updates، أو مجلد romfs. لا تحتاج فك اللعبة مرة ثانية.'
$dialog.ShowNewFolderButton = $false
if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { exit 0 }
$root = [IO.Path]::GetFullPath($dialog.SelectedPath).TrimEnd('\','/')
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('MKW_Logo_' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temporary)
try {
    $all = @(Get-ChildItem -LiteralPath $root -File -Recurse -ErrorAction Stop |
        Where-Object { $_.FullName -match '[\\/]Layout[\\/]' })
    $inventory = @('relative_path' + "`t" + 'bytes')
    $collected = @()
    $total = 0L
    foreach ($file in $all) {
        $relative = $file.FullName.Substring($root.Length).TrimStart('\','/')
        $inventory += ($relative + "`t" + $file.Length)
        # Verified layout identifiers from the 1.8.0 project manifest; actual
        # archive names/extensions are read from the user's directory, not guessed.
        if ($file.Name -match '(?i)(TitleLogo|DemoTitleLogo|TitleLauncher|TitleOptionBtn)') {
            if ($file.Length -gt 33554432 -or ($total + $file.Length) -gt 134217728) {
                throw ('حجم مورد الشعار أكبر من المتوقع: ' + $relative)
            }
            $destination = Join-Path (Join-Path $temporary 'files') $relative
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            [IO.File]::Copy($file.FullName, $destination, $false)
            $collected += $relative
            $total += $file.Length
        }
    }
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllLines((Join-Path $temporary 'Layout_inventory.tsv'), $inventory, $utf8)
    $notice = @('MKW logo source collection', 'credit: تعريب مرتضى الشمري',
        'github: https://github.com/Murtada-IQ', ('matched_archives: ' + $collected.Count),
        ('copied_bytes: ' + $total), 'Only Layout filenames and matching title archives were collected.',
        'No game files were modified.', '') + $collected
    [IO.File]::WriteAllLines((Join-Path $temporary 'COLLECTION.txt'), $notice, $utf8)
    $output = Join-Path $PSScriptRoot ('MKW_Logo_Source_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.zip')
    [IO.Compression.ZipFile]::CreateFromDirectory($temporary, $output, [IO.Compression.CompressionLevel]::Optimal, $false)
    if ($collected.Count -eq 0) {
        $message = 'لم أجد ملفات الشعار في المجلد المختار. أُنشئ ZIP لقائمة ملفات Layout حتى نحددها بدقة.'
    } else { $message = 'تم جمع ملفات الشعار فقط، وعددها ' + $collected.Count + '.' }
    [void][Windows.Forms.MessageBox]::Show(($message + "`r`n" + $output + "`r`nأرسل ملف ZIP داخل المحادثة."), 'تعريب مرتضى الشمري')
    Start-Process explorer.exe -ArgumentList ('/select,"' + $output + '"')
} catch {
    [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'تعذر جمع ملفات الشعار')
    exit 1
} finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force } }
