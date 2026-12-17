# --- Пауза в конце, чтобы окно не закрывалось ---
trap {
    Write-Host "ОШИБКА: $_" -ForegroundColor Red
    Read-Host "Нажмите Enter для выхода"
    exit 1
}

# Папка, где лежит сам скрипт (а не текущая директория)
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $ScriptDir) { $ScriptDir = (Get-Location).Path }

$InputFile  = Join-Path $ScriptDir "domains.txt"
$OutputFile = Join-Path $ScriptDir "domains_list.txt"

Write-Host "Папка скрипта: $ScriptDir"
Write-Host "Ищу файл:      $InputFile"

if (-not (Test-Path $InputFile)) {
    Write-Host "Файл 'domains.txt' не найден рядом со скриптом!" -ForegroundColor Red
    Write-Host "Создайте domains.txt в папке: $ScriptDir"
    Read-Host "Нажмите Enter для выхода"
    exit 1
}

$domains = Get-Content $InputFile -Encoding UTF8 |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and -not $_.StartsWith("#") }

if (-not $domains) {
    Write-Host "Файл domains.txt пуст или содержит только комментарии." -ForegroundColor Yellow
    Read-Host "Нажмите Enter для выхода"
    exit 0
}

$result = $domains | ForEach-Object { "`tlist domain '$_'" }

$result | Set-Content -Path $OutputFile -Encoding UTF8

Write-Host ""
Write-Host "Готово. Обработано доменов: $($domains.Count)" -ForegroundColor Green
Write-Host "Результат: $OutputFile"
Write-Host ""
Write-Host "Содержимое результата:"
$result | ForEach-Object { Write-Host $_ }

Read-Host "Нажмите Enter для выхода"