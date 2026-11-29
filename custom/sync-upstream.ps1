# 一键同步上游主仓库 (fscarmen/sing-box) 到本地并推送到你的 Fork 仓库
# 因为所有自定义逻辑都独立存放在 custom/ 与 .github/workflows/custom-ghcr.yml 中，未修改任何上游文件，合并永远零冲突！

$ErrorActionPreference = "Stop"
$RepoDir = Split-Path -Parent $PSScriptRoot
Set-Location $RepoDir

$remotes = git remote
if ($remotes -notcontains "upstream") {
    Write-Host "[1/4] 添加上游主仓库 fscarmen/sing-box..." -ForegroundColor Cyan
    git remote add upstream https://github.com/fscarmen/sing-box.git
}

Write-Host "[2/4] 拉取上游最新更新..." -ForegroundColor Cyan
git fetch upstream main

Write-Host "[3/4] 合并上游 main 分支 (零冲突保留 custom/ 自定义增强)..." -ForegroundColor Cyan
git checkout main
git merge upstream/main --no-edit

Write-Host "[4/4] 推送到你的 GitHub 仓库触发自动构建镜像..." -ForegroundColor Cyan
git push origin main

Write-Host "✅ 同步完成！GitHub Actions 将自动构建最新镜像: ghcr.io/lqdloveworld/sing-box:latest" -ForegroundColor Green
