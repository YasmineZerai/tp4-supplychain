# scripts/nettoyage.ps1 - supprime le cluster Kind du TP4 (les images et le depot restent)
# Lancement : powershell -ExecutionPolicy Bypass -File .\scripts\nettoyage.ps1
& kind delete cluster --name tp4
Write-Host "Cluster tp4 supprime." -ForegroundColor Green
