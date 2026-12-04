[CmdletBinding()]
param(
    # In a checkout of the project, this defaults to producer/config.properties.
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\producer\config.properties'),

    # For VirtualBox, point this to a Windows folder shared with the Producer VM.
    [string]$OutputRoot = (Join-Path $PSScriptRoot '..\producer\videos'),

    # Overwrite only the six generated video-01.mp4 ... video-06.mp4 files per producer folder.
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Read-ProducerCount([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Config file not found: $Path"
    }

    $found = @()
    foreach ($line in Get-Content -LiteralPath $Path) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#')) { continue }

        $parts = $trimmed -split '=', 2
        if ($parts.Count -ne 2) { continue }

        $key = $parts[0].Trim()
        $value = $parts[1].Trim()
        if ($key.Equals('p', [System.StringComparison]::OrdinalIgnoreCase)) {
            $found += $value
        }
    }

    if ($found.Count -ne 1) {
        throw "Expected exactly one p=<number> entry in $Path; found $($found.Count)."
    }

    $count = 0
    if (-not [int]::TryParse($found[0], [ref]$count) -or $count -lt 1 -or $count -gt 64) {
        throw "Invalid p value '$($found[0])'. Expected an integer between 1 and 64."
    }
    return $count
}

function New-TestClip([int]$Seed, [string]$OutputFile) {
    $hue = ($Seed * 47) % 360
    $frequency = 300 + ($Seed * 73)

    Write-Host "  Generating $(Split-Path -Leaf $OutputFile) (seed=$Seed, hue=$hue, tone=${frequency}Hz, 60s)"
    $ffmpegArgs = @(
        '-hide_banner', '-loglevel', 'error', '-y',
        '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=24',
        '-f', 'lavfi', '-i', "sine=frequency=${frequency}:sample_rate=44100",
        '-t', '60', '-vf', "hue=h=${hue}",
        '-map', '0:v:0', '-map', '1:a:0',
        '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '30', '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-b:a', '96k', '-shortest', '-movflags', '+faststart',
        $OutputFile
    )

    & ffmpeg @ffmpegArgs
    if ($LASTEXITCODE -ne 0) {
        Remove-Item -LiteralPath $OutputFile -Force -ErrorAction SilentlyContinue
        throw "FFmpeg failed while creating $OutputFile (exit code $LASTEXITCODE)."
    }
}

try {
    $ffmpegCommand = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if (-not $ffmpegCommand) {
        throw "FFmpeg was not found on PATH. Install it with: winget install -e --id Gyan.FFmpeg. Then reopen PowerShell."
    }

    $ConfigPath = [System.IO.Path]::GetFullPath($ConfigPath)
    $OutputRoot = [System.IO.Path]::GetFullPath($OutputRoot)
    $producerCount = Read-ProducerCount -Path $ConfigPath

    # If -Force is absent, check every generated target before writing anything.
    if (-not $Force) {
        for ($producer = 1; $producer -le $producerCount; $producer++) {
            for ($video = 1; $video -le 6; $video++) {
                $name = 'video-{0:D2}.mp4' -f $video
                $target = Join-Path (Join-Path $OutputRoot "producer-$producer") $name
                if (Test-Path -LiteralPath $target) {
                    throw "Refusing to overwrite existing generated file: $target`nRe-run with -Force to overwrite only video-01.mp4 through video-06.mp4."
                }
            }
        }
    }

    New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    $firstFolder = Join-Path $OutputRoot 'producer-1'
    New-Item -ItemType Directory -Path $firstFolder -Force | Out-Null

    Write-Host "Config: $ConfigPath"
    Write-Host "p=$producerCount; output root: $OutputRoot"
    Write-Host 'Generating six 60-second MP4 files per producer folder.'

    $seed = 1
    # Producer 1 gets six originals when there are multiple producers.
    # With p=1, make only five originals because video-06 will duplicate video-01.
    $lastOriginal = if ($producerCount -eq 1) { 5 } else { 6 }
    for ($video = 1; $video -le $lastOriginal; $video++) {
        $name = 'video-{0:D2}.mp4' -f $video
        New-TestClip -Seed $seed -OutputFile (Join-Path $firstFolder $name)
        $seed++
    }

    if ($producerCount -eq 1) {
        # With one producer, keep six files but make the sixth an exact duplicate of the first.
        Copy-Item -LiteralPath (Join-Path $firstFolder 'video-01.mp4') -Destination (Join-Path $firstFolder 'video-06.mp4') -Force
        Write-Host '  Replaced producer-1/video-06.mp4 with an exact duplicate of video-01.mp4'
    }
    else {
        # Each extra producer gets two byte-identical copies of producer 1 clips 1 and 2,
        # and four new unique clips. Copying preserves identical SHA-1 hashes.
        for ($producer = 2; $producer -le $producerCount; $producer++) {
            $folder = Join-Path $OutputRoot "producer-$producer"
            New-Item -ItemType Directory -Path $folder -Force | Out-Null

            Copy-Item -LiteralPath (Join-Path $firstFolder 'video-01.mp4') -Destination (Join-Path $folder 'video-01.mp4') -Force
            Copy-Item -LiteralPath (Join-Path $firstFolder 'video-02.mp4') -Destination (Join-Path $folder 'video-02.mp4') -Force
            Write-Host "  producer-$producer/video-01.mp4 duplicates producer-1/video-01.mp4"
            Write-Host "  producer-$producer/video-02.mp4 duplicates producer-1/video-02.mp4"

            for ($video = 3; $video -le 6; $video++) {
                $name = 'video-{0:D2}.mp4' -f $video
                New-TestClip -Seed $seed -OutputFile (Join-Path $folder $name)
                $seed++
            }
        }
    }

    Write-Host ''
    Write-Host 'Done. Generated file counts:'
    for ($producer = 1; $producer -le $producerCount; $producer++) {
        $folder = Join-Path $OutputRoot "producer-$producer"
        $count = @(Get-ChildItem -LiteralPath $folder -File -Filter 'video-*.mp4').Count
        Write-Host "  producer-$producer : $count video-*.mp4 files"
    }

    Write-Host ''
    Write-Host 'Duplicate check (matching SHA-1 groups):'
    $allFiles = @()
    for ($producer = 1; $producer -le $producerCount; $producer++) {
        $folder = Join-Path $OutputRoot "producer-$producer"
        $allFiles += Get-ChildItem -LiteralPath $folder -File -Filter 'video-*.mp4'
    }
    $allFiles | Get-FileHash -Algorithm SHA1 | Group-Object Hash | Where-Object Count -gt 1 | ForEach-Object {
        Write-Host "  SHA1 $($_.Name)"
        $_.Group | ForEach-Object { Write-Host "    $($_.Path)" }
    }
}
catch {
    Write-Error $_
    exit 1
}
