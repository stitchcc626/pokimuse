# Muse Desktop / DSH shell entry for native Windows PowerShell.
# Upstream: third_party/nanoMuse/harness/dsh-nanomuse (DSH bundle) and harness/desktop (Electron).
# Usage: powershell -ExecutionPolicy Bypass -File muse/bin/muse-desktop.ps1 [-Command check|install-deps|build-dsh|prepare|start] [-RelayUrl http://127.0.0.1:8787]
param(
  [ValidateSet('check','install-deps','build-dsh','prepare','start')]
  [string]$Command = 'check',
  [string]$RelayUrl = $(if ($env:MUSE_RELAY_URL) { $env:MUSE_RELAY_URL } else { 'http://127.0.0.1:8787' })
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$dsh = Join-Path $root 'third_party\nanoMuse\harness\dsh-nanomuse'
$desktop = Join-Path $root 'third_party\nanoMuse\harness\desktop'

function Require-Node {
  $node = Get-Command node -ErrorAction SilentlyContinue
  if (-not $node) { throw 'node not found on PATH (Node.js >= 22 required)' }
  $v = (& node --version).Trim()
  $major = [int]($v.TrimStart('v').Split('.')[0])
  if ($major -lt 22) { throw "Node.js >= 22 required, found $v" }
  if (-not (Get-Command npm -ErrorAction SilentlyContinue)) { throw 'npm not found on PATH' }
  return $v
}

switch ($Command) {
  'check' {
    foreach ($p in @((Join-Path $dsh 'package.json'), (Join-Path $desktop 'package.json'))) {
      if (-not (Test-Path $p)) { throw "missing $p" }
      $m = Get-Content -Raw -Encoding UTF8 $p | ConvertFrom-Json
      Write-Output "manifest ok: $p ($($m.name) $($m.version))"
    }
    if (-not (Test-Path (Join-Path $dsh 'build.mjs'))) { throw 'missing harness/dsh-nanomuse/build.mjs' }
    if (-not (Test-Path (Join-Path $desktop 'src\main.ts'))) { throw 'missing harness/desktop/src/main.ts' }
    $v = Require-Node
    & node --check (Join-Path $dsh 'build.mjs')
    if ($LASTEXITCODE -ne 0) { throw 'node --check failed for build.mjs' }
    Get-ChildItem -Path (Join-Path $desktop 'scripts') -Filter *.mjs | ForEach-Object {
      & node --check $_.FullName
      if ($LASTEXITCODE -ne 0) { throw "node --check failed for $($_.Name)" }
    }
    Write-Output "desktop-check-ok (node $v)"
  }
  'install-deps' {
    Require-Node | Out-Null
    $pnpm = Get-Command pnpm -ErrorAction SilentlyContinue
    if (-not $pnpm) { throw 'pnpm not found on PATH (required for harness/dsh-nanomuse install)' }
    Push-Location $dsh; try { & pnpm install; if ($LASTEXITCODE -ne 0) { throw 'pnpm install failed' } } finally { Pop-Location }
    Push-Location $desktop; try { & npm ci; if ($LASTEXITCODE -ne 0) { throw 'npm ci failed' } } finally { Pop-Location }
  }
  'build-dsh' {
    Require-Node | Out-Null
    if (-not (Test-Path (Join-Path $dsh 'node_modules'))) { throw 'missing dsh-nanomuse/node_modules; run install-deps first' }
    Push-Location $dsh; try { & node build.mjs; if ($LASTEXITCODE -ne 0) { throw 'build.mjs failed' } } finally { Pop-Location }
  }
  'prepare' {
    Require-Node | Out-Null
    if (-not (Test-Path (Join-Path $dsh 'lib\index.js'))) { throw 'missing dsh-nanomuse/lib/index.js; run build-dsh first' }
    Push-Location $desktop; try { & node scripts/prepare-dsh.mjs; if ($LASTEXITCODE -ne 0) { throw 'prepare-dsh failed' } } finally { Pop-Location }
  }
  'start' {
    Require-Node | Out-Null
    if (-not (Test-Path (Join-Path $desktop 'node_modules'))) { throw 'missing desktop/node_modules; run install-deps first' }
    $env:NANOMUSE_CLOUD_URL = $RelayUrl
    Write-Output "[muse] starting Electron/DSH desktop (relay=$RelayUrl)"
    Push-Location $desktop; try { & npm start; if ($LASTEXITCODE -ne 0) { throw 'desktop start failed' } } finally { Pop-Location }
  }
}
