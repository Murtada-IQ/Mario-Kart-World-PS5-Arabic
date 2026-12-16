$ErrorActionPreference = 'Stop'
$tokens = $null
$errors = $null
[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Prepare-Update.ps1'), [ref]$tokens, [ref]$errors) | Out-Null
if ($errors.Count) { throw ($errors | Out-String) }
function Hash([byte[]]$b) {
    $s = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($s.ComputeHash($b))).Replace('-', '').ToLowerInvariant() }
    finally { $s.Dispose() }
}
function Run-Prepare([string]$source, [string]$destination, [int]$expectedCode) {
    & powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $fixture 'Prepare-Update.ps1') -EbootPath $source -OutputFolder $destination
    if ($LASTEXITCODE -ne $expectedCode) { throw "Unexpected exit code: $LASTEXITCODE; expected $expectedCode" }
}
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('mkw-authoring-test-' + [Guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path (Join-Path $fixture 'Assets/Layout') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Prepare-Update.ps1') -Destination $fixture
    [byte[]]$original = 0..127
    [byte[]]$modified = $original.Clone()
    $modified[5] = 199
    $modified[6] = 200
    $source = Join-Path $fixture 'original.bin'
    [IO.File]::WriteAllBytes($source, $original)
    $spec = @{file_size=$original.Length;input_sha256=(Hash $original);output_sha256=(Hash $modified);edits=@(@{offset=5;before='0506';after='c7c8'})}
    $spec | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $fixture 'runtime-patch.json') -Encoding UTF8
    [byte[]]$asset = 1, 3, 9, 27
    [IO.File]::WriteAllBytes((Join-Path $fixture 'Assets/Layout/fixture.bin'), $asset)
    [byte[]]$manifest = [Text.Encoding]::UTF8.GetBytes("# fixture`n")
    [IO.File]::WriteAllBytes((Join-Path $fixture 'Assets/manifest.tsv'), $manifest)
    $index = @(@{path='ar_pc/Layout/fixture.bin';size=$asset.Length;sha256=(Hash $asset)},@{path='ar_pc/manifest.tsv';size=$manifest.Length;sha256=(Hash $manifest)})
    ConvertTo-Json -InputObject $index -Depth 5 | Set-Content -LiteralPath (Join-Path $fixture 'assets-index.json') -Encoding UTF8
    $output = Join-Path $fixture 'prepared'
    Run-Prepare $source $output 0
    if ((Get-FileHash -LiteralPath (Join-Path $output 'eboot.bin')).Hash.ToLowerInvariant() -ne (Hash $modified)) { throw 'Output bytes are wrong.' }
    if ((Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant() -ne (Hash $original)) { throw 'Original input was modified.' }
    Run-Prepare $source $output 0
    $wrong = Join-Path $fixture 'wrong.bin'
    [byte[]]$corrupt = $original.Clone()
    $corrupt[100] = 255
    [IO.File]::WriteAllBytes($wrong, $corrupt)
    Run-Prepare $wrong (Join-Path $fixture 'rejected') 1
    if (Test-Path -LiteralPath (Join-Path $fixture 'rejected')) { throw 'Wrong input produced output.' }
    Remove-Item -LiteralPath (Join-Path $fixture 'Assets/Layout/fixture.bin')
    Run-Prepare $source (Join-Path $fixture 'missing-asset') 1
    if (Test-Path -LiteralPath (Join-Path $fixture 'missing-asset')) { throw 'Incomplete output was committed.' }
    if (@(Get-ChildItem -LiteralPath $fixture -Directory -Filter '.mkw-ar-preparing-*').Count) { throw 'Failed preparation was not cleaned up.' }
    Write-Host 'PASS: Windows PowerShell parser, valid preparation, original preservation, idempotency, wrong input and missing asset cleanup.'
} finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
# The last child deliberately fails. Do not leak that expected native exit code to Actions.
$global:LASTEXITCODE = 0
