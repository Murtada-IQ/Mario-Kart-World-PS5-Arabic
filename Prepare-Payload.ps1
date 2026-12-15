param([string]$SourceZip, [switch]$SelfTest)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$utf8 = New-Object Text.UTF8Encoding($false, $true)
$indexPath = Join-Path $PSScriptRoot 'patches/index.json'
$index = [IO.File]::ReadAllText($indexPath, $utf8) | ConvertFrom-Json
if ($index.format -ne 'MKW-XOR-GZIP-1' -or $index.files.Count -ne 24) { throw 'Invalid patch index.' }
if (-not $SourceZip -and -not $SelfTest) {
    Add-Type -AssemblyName System.Windows.Forms
    $picker = New-Object Windows.Forms.OpenFileDialog
    $picker.Title = 'اختر ZIP لموارد Font وMals الأصلية للإصدار 1.8.0، مثل Mario_AR_Source.zip'
    $picker.Filter = 'Original resource ZIP (*.zip)|*.zip'
    if ($picker.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { throw 'لم يُحدد ملف الموارد الأصلية؛ لم تتغير إعدادات اللعبة.' }
    $SourceZip = $picker.FileName
}
if (-not ('MkwArabicDelta' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
public static class MkwArabicDelta {
    public static string Hash(byte[] data) {
        using (var sha = SHA256.Create()) {
            return BitConverter.ToString(sha.ComputeHash(data)).Replace("-", "").ToLowerInvariant();
        }
    }
    public static byte[] Apply(byte[] original, string patchPath, int length) {
        if (length < 0 || length > 33554432) throw new InvalidDataException("Invalid output size");
        byte[] output = new byte[length];
        using (var file = File.OpenRead(patchPath))
        using (var gzip = new GZipStream(file, CompressionMode.Decompress)) {
            int done = 0;
            while (done < output.Length) {
                int n = gzip.Read(output, done, output.Length - done);
                if (n == 0) throw new InvalidDataException("Truncated patch");
                done += n;
            }
            if (gzip.ReadByte() != -1) throw new InvalidDataException("Patch exceeds declared size");
        }
        int common = Math.Min(original.Length, output.Length);
        for (int i = 0; i < common; i++) output[i] ^= original[i];
        return output;
    }
}
'@
}
if ($SelfTest) {
    $temporaryPatch = [IO.Path]::GetTempFileName()
    try {
        $inputBytes = [byte[]](1,2,3,4)
        $expectedBytes = [byte[]](9,8,7,6,5,4)
        $mask = [byte[]](8,10,4,2,5,4)
        $fileStream = [IO.File]::Create($temporaryPatch)
        $gzipStream = [IO.Compression.GZipStream]::new($fileStream, [IO.Compression.CompressionLevel]::Optimal)
        try { $gzipStream.Write($mask,0,$mask.Length) } finally { $gzipStream.Dispose(); $fileStream.Dispose() }
        $rebuilt = [MkwArabicDelta]::Apply($inputBytes,$temporaryPatch,$expectedBytes.Length)
        if ([MkwArabicDelta]::Hash($rebuilt) -ne [MkwArabicDelta]::Hash($expectedBytes)) { throw 'Delta roundtrip failed' }
        $rejected = $false
        try { [void][MkwArabicDelta]::Apply($inputBytes,$temporaryPatch,5) } catch { $rejected = $true }
        if (-not $rejected) { throw 'Oversized delta was accepted' }
        Write-Output 'DELTA_SELFTEST_OK'
    } finally { Remove-Item -LiteralPath $temporaryPatch -Force }
    exit 0
}
$stage = Join-Path $PSScriptRoot ('payload-building-' + [Guid]::NewGuid().ToString('N'))
$payload = Join-Path $PSScriptRoot 'payload'
$archive = $null
try {
    if (Test-Path -LiteralPath $payload) { throw 'يوجد payload محلي بالفعل. احتفظ به أو انقله قبل إعادة التجهيز.' }
    $archive = [IO.Compression.ZipFile]::OpenRead([IO.Path]::GetFullPath($SourceZip))
    [void][IO.Directory]::CreateDirectory($stage)
    $manifest = '# تعريب مرتضى الشمري | https://github.com/Murtada-IQ' + "`n"
    foreach ($record in $index.files) {
        if ($record.path -notmatch '^(Font|Mals)/[A-Za-z0-9_./-]+$' -or $record.path.Contains('..') -or
            $record.patch -notmatch '^patches/[0-9]{2}\.xor\.gz$') { throw 'Unsafe patch path.' }
        $patchPath = Join-Path $PSScriptRoot $record.patch
        if ([MkwArabicDelta]::Hash([IO.File]::ReadAllBytes($patchPath)) -ne $record.patch_sha256) { throw 'Patch checksum mismatch.' }
        $original = $null
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.Replace('\','/')
            if (($name -eq $record.path -or $name.EndsWith('/' + $record.path, [StringComparison]::Ordinal)) -and
                $entry.Length -eq [long]$record.original_size) {
                $stream = $entry.Open(); $memory = New-Object IO.MemoryStream
                try { $stream.CopyTo($memory); $candidate = $memory.ToArray() }
                finally { $stream.Dispose(); $memory.Dispose() }
                if ([MkwArabicDelta]::Hash($candidate) -eq $record.original_sha256) { $original = $candidate; break }
            }
        }
        if ($null -eq $original) { throw ('لم أجد المصدر المطابق للإصدار 1.8.0 داخل ZIP: ' + $record.path) }
        $result = [MkwArabicDelta]::Apply($original, $patchPath, [int]$record.modified_size)
        if ([MkwArabicDelta]::Hash($result) -ne $record.modified_sha256) { throw ('Output checksum mismatch: ' + $record.path) }
        $outputPath = Join-Path $stage $record.path
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outputPath))
        [IO.File]::WriteAllBytes($outputPath, $result)
        $manifest += $record.path + "`t" + $record.modified_size + "`t" + $record.modified_sha256 + "`t" + $record.original_sha256 + "`n"
    }
    [IO.File]::WriteAllText((Join-Path $stage 'manifest.tsv'), $manifest, $utf8)
    Move-Item -LiteralPath $stage -Destination $payload
} finally {
    if ($null -ne $archive) { $archive.Dispose() }
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
