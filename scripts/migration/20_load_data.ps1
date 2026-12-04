<#
.SYNOPSIS
  Carga dos dados do backup do Lovable no projeto Supabase pbmaoogulctyeclskstq,
  pelo Session Pooler (IPv4, porta 5432). Compativel com Windows PowerShell 5.1 e PowerShell 7.

.DESCRIPTION
  Somente execute com autorizacao explicita para a carga remota.

  Etapas (nenhuma conexao ao banco ate a etapa 6):
    1. Confere o SHA-256 dos arquivos do kit (SHA256SUMS).
    2. Confere o SHA-256 do backup.
    3. Confere pg_restore e psql (mesma versao, >= 17.6).
    4. Valida o host do Session Pooler.
    5. Gera data.sql numa pasta temporaria acessivel so ao usuario atual e confere que
       ele contem apenas comandos de carga de dados (COPY / setval / SET).
       Se o pg_restore nao suportar a compressao do backup, para aqui.
    6. Pede a senha do banco (digitada, nunca gravada), faz uma consulta de leitura e
       mostra o estado atual do destino.
    7. Pede confirmacao (digitar o ref do projeto) e executa, numa UNICA transacao:
         21_wipe.sql -> data.sql -> 22_post_load.sql
       Qualquer erro desfaz tudo.
    8. Apaga data.sql e a senha da memoria do processo. Imprime somente contagens.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\20_load_data.ps1 `
    -BackupPath 'C:\nura\db_cluster.backup' `
    -PgBin 'C:\pgsql\bin' `
    -PoolerHost 'aws-1-sa-east-1.pooler.supabase.com'
#>
param(
  [Parameter(Mandatory = $true)][string]$BackupPath,
  [Parameter(Mandatory = $true)][string]$PgBin,
  [Parameter(Mandatory = $true)][string]$PoolerHost
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$ProjectRef = 'pbmaoogulctyeclskstq'
$ExpectedBackupSha256 = 'd5994a0ff13e673a1d9b8c90b069a966cb6c715cec6be9f0e3dd0d974b478d7a'
$MinPgVersion = [version]'17.6'
$KitDir = $PSScriptRoot
$IsWin = ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)
$ExeSuffix = ''
if ($IsWin) { $ExeSuffix = '.exe' }

function Step([string]$msg) { Write-Host ''; Write-Host "==> $msg" -ForegroundColor Cyan }
function Fail([string]$msg) { Write-Host ''; Write-Host "ERRO: $msg" -ForegroundColor Red; exit 1 }

function Get-Sha256([string]$path) {
  return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-PgVersion([string]$exe) {
  $out = & $exe --version 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) {
    Fail ("nao foi possivel executar $exe (codigo $LASTEXITCODE). Se o Windows indicar VCRUNTIME140.dll ausente, " +
          "instale o Microsoft Visual C++ Redistributable x64: https://aka.ms/vs/17/release/vc_redist.x64.exe")
  }
  if ($out -notmatch '\(PostgreSQL\)\s+(\d+)\.(\d+)') { Fail "versao nao reconhecida: $out" }
  return [version]("{0}.{1}" -f $Matches[1], $Matches[2])
}

$TempDir = $null
$Bstr = [IntPtr]::Zero

try {
  if ([Console]::IsInputRedirected) { Fail 'execute em uma janela interativa do PowerShell (a senha e a confirmacao sao digitadas)' }

  # 1. Kit
  Step '1/8 Conferindo os arquivos do kit (SHA256SUMS)'
  $sumsPath = Join-Path $KitDir 'SHA256SUMS'
  if (-not (Test-Path -LiteralPath $sumsPath)) { Fail 'SHA256SUMS nao encontrado na pasta do kit' }
  $expectedFiles = @('21_wipe.sql', '22_post_load.sql', 'restore.list')
  $seen = @{}
  foreach ($line in [System.IO.File]::ReadAllLines($sumsPath)) {
    if ($line.Trim() -eq '') { continue }
    if ($line -notmatch '^([0-9a-f]{64})\s+\*?(\S+)$') { Fail "linha invalida em SHA256SUMS: $line" }
    $hash = $Matches[1]; $name = $Matches[2]
    $p = Join-Path $KitDir $name
    if (-not (Test-Path -LiteralPath $p)) { Fail "arquivo do kit ausente: $name" }
    if ((Get-Sha256 $p) -ne $hash) { Fail "SHA-256 divergente: $name (kit corrompido ou alterado)" }
    $seen[$name] = $true
    Write-Host "  OK  $name"
  }
  foreach ($f in $expectedFiles) { if (-not $seen.ContainsKey($f)) { Fail "SHA256SUMS nao cobre $f" } }

  # 2. Backup
  Step '2/8 Conferindo o SHA-256 do backup (pode levar alguns segundos)'
  if (-not (Test-Path -LiteralPath $BackupPath)) { Fail "backup nao encontrado: $BackupPath" }
  $BackupPath = (Resolve-Path -LiteralPath $BackupPath).ProviderPath
  $bh = Get-Sha256 $BackupPath
  if ($bh -ne $ExpectedBackupSha256) { Fail "SHA-256 do backup divergente ($bh). Use o arquivo exportado em 03/12/2026." }
  Write-Host '  OK  backup confere'

  # 3. Ferramentas
  Step '3/8 Conferindo pg_restore e psql'
  if (-not (Test-Path -LiteralPath $PgBin)) { Fail "pasta nao encontrada: $PgBin" }
  $PgBin = (Resolve-Path -LiteralPath $PgBin).ProviderPath
  $PgRestore = Join-Path $PgBin ('pg_restore' + $ExeSuffix)
  $Psql = Join-Path $PgBin ('psql' + $ExeSuffix)
  foreach ($e in @($PgRestore, $Psql)) { if (-not (Test-Path -LiteralPath $e)) { Fail "nao encontrado: $e" } }
  $vr = Get-PgVersion $PgRestore
  $vp = Get-PgVersion $Psql
  if ($vr -lt $MinPgVersion -or $vp -lt $MinPgVersion) { Fail "requer PostgreSQL >= $MinPgVersion (pg_restore $vr, psql $vp)" }
  if ($vr.Major -ne $vp.Major) { Fail "pg_restore ($vr) e psql ($vp) devem ser da mesma versao principal" }
  Write-Host "  OK  pg_restore $vr, psql $vp"

  # 4. Host
  Step '4/8 Validando o host do Session Pooler'
  if ($PoolerHost -notmatch '^aws-\d+-[a-z]+-[a-z]+-\d+\.pooler\.supabase\.com$') {
    Fail "host inesperado: $PoolerHost (copie do botao Connect > Session pooler do dashboard)"
  }
  Write-Host "  OK  $PoolerHost : 5432, usuario postgres.$ProjectRef, sslmode=require"

  # 5. data.sql
  Step '5/8 Gerando data.sql em pasta temporaria restrita'
  $TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('nura-load-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $TempDir | Out-Null
  if ($IsWin) {
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    & icacls $TempDir /inheritance:r /grant:r ("{0}:(OI)(CI)F" -f $me) | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail 'icacls falhou ao restringir a pasta temporaria' }
  } else {
    & chmod 700 $TempDir
  }
  $DataSql = Join-Path $TempDir 'data.sql'
  $RestoreList = Join-Path $KitDir 'restore.list'
  & $PgRestore --data-only --no-owner --no-privileges -L $RestoreList -f $DataSql $BackupPath
  if ($LASTEXITCODE -ne 0) {
    Fail 'pg_restore falhou (ex.: compressao do backup nao suportada por estes binarios). Nenhuma conexao foi feita.'
  }

  # Somente comandos de carga fora dos blocos COPY
  $expectedCopies = @(Get-Content -LiteralPath $RestoreList | Where-Object { $_ -match '^\d+;.* TABLE DATA ' }).Count
  $copies = 0; $inCopy = $false; $n = 0
  foreach ($line in [System.IO.File]::ReadLines($DataSql)) {
    $n++
    if ($inCopy) { if ($line -eq '\.') { $inCopy = $false }; continue }
    if ($line -match '^COPY [a-z_]+\.[a-z_]+ \(.*\) FROM stdin;$') { $inCopy = $true; $copies++; continue }
    if ($line -eq '' -or $line.StartsWith('--') -or $line.StartsWith('SET ') -or
        $line.StartsWith('SELECT pg_catalog.set_config(') -or $line.StartsWith('SELECT pg_catalog.setval(') -or
        $line -match '^\\(un)?restrict [A-Za-z0-9]+$') { continue }
    Fail "data.sql contem comando inesperado na linha $n; carga cancelada"
  }
  if ($inCopy) { Fail 'data.sql terminou dentro de um bloco COPY' }
  if ($copies -ne $expectedCopies) { Fail "data.sql tem $copies blocos COPY; esperado $expectedCopies" }
  Write-Host "  OK  $copies tabelas, somente comandos de carga"

  # 6. Senha e leitura do destino
  Step '6/8 Conexao (somente leitura)'
  $sec = Read-Host -AsSecureString "Senha do banco (Settings > Database) do projeto $ProjectRef"
  $Bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
  $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($Bstr)
  $env:PGHOST = $PoolerHost
  $env:PGPORT = '5432'
  $env:PGDATABASE = 'postgres'
  $env:PGUSER = "postgres.$ProjectRef"
  $env:PGSSLMODE = 'require'
  $env:PGCONNECT_TIMEOUT = '20'
  $env:PGAPPNAME = 'nura-migration-load'
  $env:PGCLIENTENCODING = 'UTF8'
  $pre = & $Psql -X -A -t -P pager=off -v ON_ERROR_STOP=1 -c "SELECT format('usuario=%s migrations=%s homolog_guard=%s auth.users=%s profiles=%s', current_user, (SELECT count(*) FROM supabase_migrations.schema_migrations), to_regnamespace('homolog_guard') IS NOT NULL, (SELECT count(*) FROM auth.users), (SELECT count(*) FROM public.profiles))"
  if ($LASTEXITCODE -ne 0) { Fail 'nao foi possivel conectar (confira senha e host). Nada foi alterado.' }
  Write-Host "  Destino atual: $pre"

  # 7. Confirmacao e carga
  Step '7/8 Carga em transacao unica'
  Write-Host '  ATENCAO: todos os dados de public e todos os usuarios do destino serao substituidos pelos do backup.' -ForegroundColor Yellow
  $confirm = Read-Host "  Para continuar, digite o ref do projeto ($ProjectRef)"
  if ($confirm -ne $ProjectRef) { Fail 'confirmacao nao confere. Nada foi alterado.' }
  $wipe = Join-Path $KitDir '21_wipe.sql'
  $post = Join-Path $KitDir '22_post_load.sql'
  & $Psql -X -1 -q -P pager=off -v ON_ERROR_STOP=1 -f $wipe -f $DataSql -f $post
  if ($LASTEXITCODE -ne 0) { Fail 'a carga falhou e foi desfeita por completo (transacao unica). Nada foi alterado.' }

  Step '8/8 Concluido'
  Write-Host '  Carga concluida. As contagens acima sao o resumo (sem dados pessoais).' -ForegroundColor Green
}
finally {
  if ($Bstr -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($Bstr) }
  foreach ($v in @('PGPASSWORD', 'PGHOST', 'PGPORT', 'PGDATABASE', 'PGUSER', 'PGSSLMODE', 'PGCONNECT_TIMEOUT', 'PGAPPNAME', 'PGCLIENTENCODING')) {
    Remove-Item -LiteralPath ("Env:" + $v) -ErrorAction SilentlyContinue
  }
  if ($TempDir -and (Test-Path -LiteralPath $TempDir)) { Remove-Item -LiteralPath $TempDir -Recurse -Force }
}
