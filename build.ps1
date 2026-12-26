#Requires -Version 7
# Builds the app into docs/, the folder GitHub Pages serves.
#   .\build.ps1          test and build
#   .\build.ps1 -Serve   the same, then serve it at http://localhost:8080
param(
	[switch]$Serve,
	[string]$Odin = 'odin'
)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

if (-not (Get-Command $Odin -ErrorAction SilentlyContinue)) {
	throw "Odin was not found. Install it with 'winget install odin-lang.Odin', or pass -Odin path\to\odin.exe."
}

$testExe = Join-Path ([IO.Path]::GetTempPath()) 'fstrength_test.exe'
& $Odin test source/training -vet -strict-style "-out:$testExe"
if ($LASTEXITCODE) { throw 'Tests failed.' }

if (Test-Path docs) { Remove-Item docs -Recurse -Force }
New-Item -ItemType Directory docs | Out-Null

& $Odin build source/web -target:js_wasm32 -o:size -vet -strict-style -out:docs/fstrength.wasm
if ($LASTEXITCODE) { throw 'Build failed.' }

Copy-Item web/* docs
Copy-Item (Join-Path (& $Odin root) 'core/sys/wasm/js/odin.js') docs
New-Item docs/.nojekyll | Out-Null

# Tell the offline worker what to keep, and give it a version that changes
# whenever any file does.
$files = Get-ChildItem docs -File | Where-Object Name -notin 'sw.js', '.nojekyll' | Sort-Object Name
$hashes = ($files + (Get-Item docs/sw.js) | Get-FileHash -Algorithm SHA256).Hash -join ''
$version = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($hashes))).Substring(0, 12).ToLower()
$list = (@('"./"') + ($files | ForEach-Object { '"' + $_.Name + '"' })) -join ', '
$sw = (Get-Content docs/sw.js -Raw).Replace('__VERSION__', $version).Replace('/*__FILES__*/', $list)
Set-Content docs/sw.js $sw -NoNewline

'Built docs/ ({0:N0} KB), version {1}' -f ((Get-ChildItem docs -File | Measure-Object Length -Sum).Sum / 1KB), $version

if ($Serve) {
	'Serving http://localhost:8080 (Ctrl+C to stop)'
	py -m http.server 8080 --directory docs
}
