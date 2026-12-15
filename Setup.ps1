param([switch]$SelfTest)
$ErrorActionPreference = 'Stop'
$script:Base = $PSScriptRoot
$script:Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
$script:Credit = 'تعريب مرتضى الشمري'
$script:GitHub = 'https://github.com/Murtada-IQ'

function Hash-Bytes([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-ModSetting([string]$Text) {
    $Text = $Text.TrimStart([char]65279)
    $foundSettings = [regex]::Matches($Text, '(?im)^[\t ]*(?:PW_)?romfs_mods[\t ]*=[\t ]*([^\r\n]*)')
    if ($foundSettings.Count -eq 0) { return @{ Present = $false; Raw = ''; Value = '' } }
    $raw = $foundSettings[$foundSettings.Count - 1].Groups[1].Value.Trim()
    return @{ Present = $true; Raw = $raw; Value = $raw.Trim('"') }
}

function Set-ModSetting([string]$Text, [bool]$Present, [string]$Value) {
    if ($Value.Contains("`r") -or $Value.Contains("`n")) { throw 'Invalid setting value.' }
    $bom = ''
    if ($Text.StartsWith([string][char]65279)) { $bom = [string][char]65279; $Text = $Text.Substring(1) }
    $pattern = '(?im)^[\t ]*(?:PW_)?romfs_mods[\t ]*=[^\r\n]*(?:\r?\n|$)'
    $newline = "`n"
    if ($Text.Contains("`r`n")) { $newline = "`r`n" }
    $clean = [regex]::Replace($Text, $pattern, '')
    if ($Present) { return $bom + 'romfs_mods = ' + $Value + $newline + $clean }
    return $bom + $clean
}

function New-FtpRequest([string]$Remote, [string]$Method) {
    $segments = @($Remote.TrimStart('/').Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) })
    # The extra slash escapes the FTP login directory and addresses PS5 absolute paths.
    $url = 'ftp://' + $script:HostAddress + ':' + $script:FtpPort + '//'+ ($segments -join '/')
    $request = [Net.FtpWebRequest]::Create($url)
    $request.Method = $Method
    $request.Credentials = $script:FtpCredential
    $request.UseBinary = $true
    $request.UsePassive = $true
    $request.KeepAlive = $false
    $request.Proxy = $null
    $request.Timeout = 20000
    $request.ReadWriteTimeout = 20000
    return $request
}

function Get-RemoteBytes([string]$Remote) {
    $request = New-FtpRequest $Remote 'RETR'
    $response = $null
    $stream = $null
    $memory = New-Object IO.MemoryStream
    try {
        $response = $request.GetResponse()
        $stream = $response.GetResponseStream()
        $stream.CopyTo($memory)
        return ,$memory.ToArray()
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
        if ($null -ne $response) { $response.Close() }
        $memory.Dispose()
    }
}

function Put-RemoteBytes([string]$Remote, [byte[]]$Bytes) {
    $request = New-FtpRequest $Remote 'STOR'
    $request.ContentLength = $Bytes.LongLength
    $stream = $request.GetRequestStream()
    try { $stream.Write($Bytes, 0, $Bytes.Length) } finally { $stream.Dispose() }
    $response = $request.GetResponse()
    $response.Close()
    if ((Hash-Bytes (Get-RemoteBytes $Remote)) -ne (Hash-Bytes $Bytes)) {
        throw ('فشل التحقق بعد رفع: ' + $Remote)
    }
}

function Make-RemoteDirectory([string]$Remote) {
    $request = New-FtpRequest $Remote 'MKD'
    try { $response = $request.GetResponse(); $response.Close() }
    catch {
        # Some servers return 550 when the directory already exists. A successful
        # listing distinguishes that case from a missing/unwritable directory.
        $probe = New-FtpRequest $Remote 'NLST'
        $response = $probe.GetResponse()
        $response.Close()
    }
}

function Rename-RemoteFile([string]$Remote, [string]$NewName) {
    if ($NewName.Contains('/') -or $NewName.Contains('\')) { throw 'Rename must stay in the same directory.' }
    $request = New-FtpRequest $Remote 'RENAME'
    $request.RenameTo = $NewName
    $response = $request.GetResponse()
    $response.Close()
}

function Commit-Config([string]$Root, [byte[]]$Before, [byte[]]$After) {
    $id = [Guid]::NewGuid().ToString('N').Substring(0, 12)
    $temporaryName = 'portworld.ini.murtada-new-' + $id
    $backupName = 'portworld.ini.murtada-before-' + $id
    Put-RemoteBytes ($Root + '/' + $temporaryName) $After
    if ((Hash-Bytes (Get-RemoteBytes ($Root + '/portworld.ini'))) -ne (Hash-Bytes $Before)) {
        throw 'تغير ملف الإعدادات أثناء النقل. لم يُفعّل التعريب. أغلق اللعبة وأعد المحاولة.'
    }
    Rename-RemoteFile ($Root + '/portworld.ini') $backupName
    try { Rename-RemoteFile ($Root + '/' + $temporaryName) 'portworld.ini' }
    catch {
        $firstError = $_.Exception.Message
        try { Rename-RemoteFile ($Root + '/' + $backupName) 'portworld.ini' }
        catch { throw ('تعذرت استعادة اسم ملف الإعدادات. أعد تسمية ' + $backupName + ' إلى portworld.ini. ' + $firstError) }
        throw ('تعذر تفعيل الإعدادات؛ أُعيد الملف السابق. ' + $firstError)
    }
    return ($Root + '/' + $backupName)
}

function Get-CheckedPayload {
    $folder = Join-Path $script:Base 'payload'
    $manifest = Join-Path $folder 'manifest.tsv'
    if (-not (Test-Path -LiteralPath $manifest)) {
        & (Join-Path $script:Base 'Prepare-Payload.ps1')
    }
    $records = @()
    $seen = @{}
    foreach ($line in [IO.File]::ReadAllLines($manifest, $script:Utf8)) {
        if (-not $line -or $line.StartsWith('#')) { continue }
        $parts = $line.Split("`t")
        if ($parts.Count -ne 4 -or $parts[0] -notmatch '^(Font|Mals)/[A-Za-z0-9_./-]+$' -or $parts[0].Contains('..')) {
            throw 'ملف manifest.tsv غير صالح.'
        }
        if ($seen.ContainsKey($parts[0])) { throw 'Duplicate manifest path.' }
        $seen[$parts[0]] = $true
        $path = Join-Path $folder $parts[0]
        $bytes = [IO.File]::ReadAllBytes($path)
        if ($bytes.LongLength -ne [long]$parts[1] -or (Hash-Bytes $bytes) -ne $parts[2]) {
            throw ('ملف التعريب ناقص أو تغيّر: ' + $parts[0])
        }
        $records += @{ Relative = $parts[0]; Local = $path }
    }
    if ($records.Count -ne 24) { throw 'عدد ملفات الحزمة غير مطابق لهذه النسخة.' }
    $records += @{ Relative = 'manifest.tsv'; Local = $manifest }
    return $records
}

function Get-OwnState([string]$Overlay, [string]$Root) {
    if ($Overlay -notmatch ('^' + [regex]::Escape($Root) + '/ar_murtada_[a-f0-9]{12}$')) {
        throw 'التعريب النشط لم يُثبّت بهذه الأداة. لم تتغير الملفات.'
    }
    $state = $script:Utf8.GetString((Get-RemoteBytes ($Overlay + '/install-state.json'))) | ConvertFrom-Json
    if ($state.format -ne 1 -or $state.root -ne $Root -or $state.overlay -ne $Overlay) { throw 'بيانات الاستعادة غير مطابقة.' }
    if ($state.previous_raw -match '[\r\n]' -or $state.previous_raw.Length -gt 2048) { throw 'Invalid restore setting.' }
    return $state
}

function Read-Connection {
    $address = $null
    if (-not [Net.IPAddress]::TryParse($script:IpBox.Text.Trim(), [ref]$address) -or
        $address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) { throw 'اكتب عنوان IPv4 للـPS5.' }
    $port = 0
    if (-not [int]::TryParse($script:PortBox.Text.Trim(), [ref]$port) -or $port -lt 1 -or $port -gt 65535) {
        throw 'اكتب منفذ FTP الظاهر في تطبيق FTP على جهازك. منفذ مدير الملفات 8888 هو HTTP.'
    }
    $root = $script:RootBox.Text.Trim().TrimEnd('/')
    if ($root -notmatch '^/(data/homebrew/PPSA99180/mkwps5|mnt/(usb[0-7]|ext[01])/(homebrew/PPSA99180/)?mkwps5)$') {
        throw 'اختر مجلد تشغيل mkwps5 الفعّال الذي يحتوي portworld.ini.'
    }
    if (-not $script:ClosedBox.Checked) { throw 'أغلق اللعبة أولاً وفعّل مربع التأكيد.' }
    $script:HostAddress = $address.ToString()
    $script:FtpPort = $port
    $userName = $script:UserBox.Text
    if (-not $userName) { $userName = 'anonymous' }
    $script:FtpCredential = New-Object Net.NetworkCredential($userName, $script:PassBox.Text)
    return $root
}

function Log([string]$Message) {
    $script:LogBox.AppendText($Message + "`r`n")
    [Windows.Forms.Application]::DoEvents()
}

function Run-Operation([bool]$Remove) {
    $script:Busy = $true
    $script:InstallButton.Enabled = $false
    $script:RemoveButton.Enabled = $false
    try {
        $root = Read-Connection
        if (-not $Remove) { $records = @(Get-CheckedPayload) }
        Log 'قراءة إعدادات اللعبة...'
        $before = Get-RemoteBytes ($root + '/portworld.ini')
        $config = $script:Utf8.GetString($before)
        if ($config -notmatch '(?im)^\s*romfs\s*=' -or $config -notmatch '(?im)^\s*ps5_') {
            throw 'هذا الملف لا يشبه إعدادات PortWorld على PS5.'
        }
        $setting = Get-ModSetting $config
        if ($Remove) {
            $state = Get-OwnState $setting.Value $root
            $after = Set-ModSetting $config ([bool]$state.previous_present) ([string]$state.previous_raw)
            $backup = Commit-Config $root $before ($script:Utf8.GetBytes($after))
            Log ('تم إلغاء التفعيل واسترجاع مسار التعديل السابق. نسخة الإعدادات: ' + $backup)
        } else {
            if (-not $script:VersionBox.Checked) { throw 'تأكد من أن بيانات اللعبة للإصدار 1.8.0 قبل التثبيت.' }
            $previousPresent = $setting.Present
            $previousRaw = $setting.Raw
            if ($setting.Value -match ('^' + [regex]::Escape($root) + '/ar_murtada_')) {
                $state = Get-OwnState $setting.Value $root
                $previousPresent = [bool]$state.previous_present
                $previousRaw = [string]$state.previous_raw
            } elseif ($setting.Value -and $setting.Value -ne '0' -and $setting.Value -ne ($root + '/ar_pc')) {
                throw ('يوجد تعديل آخر نشط: ' + $setting.Value + '. أعد إعداداته إلى 0 قبل استعمال هذا المثبّت.')
            }
            $overlay = $root + '/ar_murtada_' + [Guid]::NewGuid().ToString('N').Substring(0,12)
            Make-RemoteDirectory $overlay
            $created = @{}; $created[$overlay] = $true
            $number = 0
            foreach ($record in $records) {
                $parent = $overlay
                $segments = $record.Relative.Split('/')
                for ($i = 0; $i -lt ($segments.Count - 1); $i++) {
                    $parent += '/' + $segments[$i]
                    if (-not $created.ContainsKey($parent)) { Make-RemoteDirectory $parent; $created[$parent] = $true }
                }
                $number++
                Log ("[$number/$($records.Count)] " + $record.Relative)
                Put-RemoteBytes ($overlay + '/' + $record.Relative) ([IO.File]::ReadAllBytes($record.Local))
            }
            $state = [ordered]@{ format = 1; root = $root; overlay = $overlay; previous_present = $previousPresent;
                previous_raw = $previousRaw; credit = $script:Credit; github = $script:GitHub; version = '1.0-preview' }
            Put-RemoteBytes ($overlay + '/install-state.json') ($script:Utf8.GetBytes(($state | ConvertTo-Json)))
            $after = Set-ModSetting $config $true $overlay
            Log 'اكتمل فحص الملفات المرفوعة. تفعيل التعريب...'
            $backup = Commit-Config $root $before ($script:Utf8.GetBytes($after))
            Log ('تم التثبيت. نسخة الإعدادات السابقة: ' + $backup)
            Log 'شغّل اللعبة مع اختيار الإنجليزية الأمريكية أو البريطانية. إعدادات الأداء واللغة محفوظة.'
        }
    } catch {
        Log ('توقف: ' + $_.Exception.Message)
        Log 'إذا ظهر Permission denied، يحتاج مجلد تشغيل اللعبة صلاحية الكتابة من خادم FTP.'
    } finally {
        $script:Busy = $false
        $script:InstallButton.Enabled = $true
        $script:RemoveButton.Enabled = $true
        $script:FtpCredential = $null
    }
}

if ($SelfTest) {
    $sample = "; test`r`nromfs = game.nup`r`n[display]`r`nfps = 60`r`n[controls]`r`nrumble = 1`r`n"
    $changed = Set-ModSetting $sample $true '/data/test/ar_murtada_123456789abc'
    if ((Get-ModSetting $changed).Value -ne '/data/test/ar_murtada_123456789abc') { throw 'Set failed' }
    if ((Set-ModSetting $changed $false '') -cne $sample) { throw ('Uninstall roundtrip failed; expected=' + ($sample | ConvertTo-Json -Compress) + '; actual=' + ((Set-ModSetting $changed $false '') | ConvertTo-Json -Compress)) }
    $duplicates = "romfs_mods = /old`nPW_ROMFS_MODS = /last`n[language]`nlang = en-US`n"
    if ((Get-ModSetting $duplicates).Value -ne '/last') { throw 'Last key must win' }
    $one = Set-ModSetting $duplicates $true '/new'
    if ([regex]::Matches($one, '(?im)^romfs_mods\s*=').Count -ne 1) { throw 'Duplicate removal failed' }
    if (-not $one.Contains('lang = en-US')) { throw 'Language changed' }
    $bomText = [string][char]65279 + $sample
    $withBom = Set-ModSetting $bomText $true '/new'
    if ((Get-ModSetting $withBom).Value -ne '/new' -or -not $withBom.StartsWith([string][char]65279)) { throw 'BOM handling failed' }
    if ((Set-ModSetting $withBom $false '') -cne $bomText) { throw 'BOM roundtrip failed' }
    if (Test-Path -LiteralPath (Join-Path $script:Base 'payload/manifest.tsv')) {
        $checked = @(Get-CheckedPayload)
        if ($checked.Count -ne 25) { throw 'Payload validation failed' }
    }
    Write-Output 'SELFTEST_OK'
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$form = New-Object Windows.Forms.Form
$form.Text = 'Mario Kart World PS5 | ' + $script:Credit
$form.ClientSize = New-Object Drawing.Size(720, 660)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.Font = New-Object Drawing.Font('Segoe UI', 10)
$form.RightToLeft = 'Yes'
$form.RightToLeftLayout = $true
$form.Add_FormClosing({ param($sender, $eventArgs) if ($script:Busy) { $eventArgs.Cancel = $true } })

function Add-Label([string]$Text, [int]$X, [int]$Y, [int]$Width = 670) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $Text; $label.Location = New-Object Drawing.Point($X,$Y)
    $label.Size = New-Object Drawing.Size($Width,25); $form.Controls.Add($label)
}
function Add-Box([string]$Text, [int]$X, [int]$Y, [int]$Width = 500) {
    $box = New-Object Windows.Forms.TextBox
    $box.Text = $Text; $box.Location = New-Object Drawing.Point($X,$Y)
    $box.Size = New-Object Drawing.Size($Width,26); $box.RightToLeft = 'No'
    $form.Controls.Add($box); return $box
}
Add-Label $script:Credit 20 15
Add-Label 'إصدار معاينة للمثبّت | بيانات اللعبة 1.8.0 | PPSA99180' 20 45
Add-Label 'عنوان IP للـPS5' 20 90 180
$script:IpBox = Add-Box '' 210 87 480
Add-Label 'منفذ خادم FTP' 20 128 180
$script:PortBox = Add-Box '' 210 125 480
Add-Label 'اسم المستخدم (اختياري)' 20 166 180
$script:UserBox = Add-Box '' 210 163 480
Add-Label 'كلمة المرور (اختياري)' 20 204 180
$script:PassBox = Add-Box '' 210 201 480
$script:PassBox.UseSystemPasswordChar = $true
Add-Label 'مجلد تشغيل اللعبة الفعّال' 20 242
$script:RootBox = Add-Box '/data/homebrew/PPSA99180/mkwps5' 20 270 670
$script:ClosedBox = New-Object Windows.Forms.CheckBox
$script:ClosedBox.Text = 'اللعبة مغلقة، والحاسوب والـPS5 على الشبكة المحلية نفسها.'
$script:ClosedBox.Location = New-Object Drawing.Point(20,310); $script:ClosedBox.Size = New-Object Drawing.Size(670,27)
$form.Controls.Add($script:ClosedBox)
$script:VersionBox = New-Object Windows.Forms.CheckBox
$script:VersionBox.Text = 'بيانات نسختي 1.8.0؛ تعريب هذه النسخة يستخدم خيار اللغة الإنجليزية.'
$script:VersionBox.Location = New-Object Drawing.Point(20,340); $script:VersionBox.Size = New-Object Drawing.Size(670,27)
$form.Controls.Add($script:VersionBox)
$script:InstallButton = New-Object Windows.Forms.Button
$script:InstallButton.Text = 'تثبيت التعريب'; $script:InstallButton.Location = New-Object Drawing.Point(20,380)
$script:InstallButton.Size = New-Object Drawing.Size(215,38); $script:InstallButton.Add_Click({ Run-Operation $false })
$form.Controls.Add($script:InstallButton)
$script:RemoveButton = New-Object Windows.Forms.Button
$script:RemoveButton.Text = 'إلغاء التفعيل / استعادة السابق'; $script:RemoveButton.Location = New-Object Drawing.Point(250,380)
$script:RemoveButton.Size = New-Object Drawing.Size(265,38); $script:RemoveButton.Add_Click({ Run-Operation $true })
$form.Controls.Add($script:RemoveButton)
$link = New-Object Windows.Forms.LinkLabel
$link.Text = 'GitHub | playmurtada'; $link.Location = New-Object Drawing.Point(530,389)
$link.Size = New-Object Drawing.Size(170,25); $link.Add_LinkClicked({ Start-Process $script:GitHub })
$form.Controls.Add($link)
$script:LogBox = New-Object Windows.Forms.TextBox
$script:LogBox.Multiline = $true; $script:LogBox.ReadOnly = $true; $script:LogBox.ScrollBars = 'Vertical'
$script:LogBox.Location = New-Object Drawing.Point(20,435); $script:LogBox.Size = New-Object Drawing.Size(670,180)
$form.Controls.Add($script:LogBox)
Add-Label 'اعتمادات النصوص والخطوط: CREDITS_AR.txt | الشعار العربي قيد التجهيز' 20 628
$script:Busy = $false
[void]$form.ShowDialog()
