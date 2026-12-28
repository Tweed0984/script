
# ============================================================
# Windows 主路由 / 旁路由快速切换工具
# 主路由：DHCP 自动获取全部参数
# 旁路由：重新获取 DHCP 地址 -> 固定 IP -> 指定网关和 DNS
# ============================================================

# Windows PowerShell 5.1 中文编码兼容
chcp.com 65001 > $null

[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$InterfaceAlias = "以太网"
$BypassGateway  = "10.50.0.141"
$BypassDNS      = "10.50.0.141"
$MainGateway    = "10.50.0.1"

# 管理员权限
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)

if (-not $principal.IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)) {
    Write-Host "请使用管理员身份运行！" -ForegroundColor Red
    Read-Host "按回车退出"
    exit
}

# 网卡检查
$adapter = Get-NetAdapter -Name $InterfaceAlias -ErrorAction SilentlyContinue

if (-not $adapter -or $adapter.Status -ne "Up") {
    Write-Host "网卡不存在或未连接！" -ForegroundColor Red
    Read-Host "按回车退出"
    exit
}

$ifIndex = $adapter.ifIndex

# 执行 netsh，不依赖输出编码
function Invoke-Netsh {
    param([string[]]$Arguments)

    $null = & netsh.exe @Arguments 2>&1
}

# 等待 DHCP 启用
function Wait-DHCPEnabled {

    for ($i = 0; $i -lt 15; $i++) {

        $state = Get-NetIPInterface `
            -InterfaceIndex $ifIndex `
            -AddressFamily IPv4

        if ($state.Dhcp -eq "Enabled") {
            return
        }

        Start-Sleep -Seconds 1
    }

    throw "DHCP 启用失败。"
}

# 获取本次 DHCP 分配的网络参数
function Get-DHCPNetworkInfo {

    Write-Host "正在等待 DHCP 分配网络参数..." -ForegroundColor Cyan

    for ($i = 0; $i -lt 40; $i++) {

        $ip = Get-NetIPAddress `
            -InterfaceIndex $ifIndex `
            -AddressFamily IPv4 `
            -ErrorAction SilentlyContinue |
            Where-Object {
                $_.IPAddress -match '^10\.50\.0\.\d+$' -and
                $_.AddressState -eq "Preferred"
            } |
            Select-Object -First 1

        $route = Get-NetRoute `
            -InterfaceIndex $ifIndex `
            -DestinationPrefix "0.0.0.0/0" `
            -ErrorAction SilentlyContinue |
            Where-Object {
                $_.NextHop -eq $MainGateway
            } |
            Select-Object -First 1

        if ($ip -and $route) {
            return @{
                IPAddress    = $ip.IPAddress
                PrefixLength = $ip.PrefixLength
                Gateway      = $route.NextHop
            }
        }

        Start-Sleep -Seconds 1
    }

    throw "DHCP 获取超时，未获得预期的公司网络参数。"
}

# 子网掩码转换
function Convert-PrefixToMask {
    param([int]$PrefixLength)

    $bytes = [byte[]]::new(4)

    for ($i = 0; $i -lt 4; $i++) {
        $bits = [Math]::Min(
            [Math]::Max($PrefixLength - ($i * 8), 0), 8
        )

        $bytes[$i] = if ($bits -eq 0) {
            0
        }
        else {
            [byte](256 - [Math]::Pow(2, 8 - $bits))
        }
    }

    return ([System.Net.IPAddress]::new($bytes)).ToString()
}

# 启用 DHCP
function Enable-DHCP {

    Write-Host "正在启用 DHCP..." -ForegroundColor Cyan

    Invoke-Netsh @(
        "interface", "ipv4", "set", "address",
        "name=$InterfaceAlias",
        "source=dhcp"
    )

    Wait-DHCPEnabled

    Invoke-Netsh @(
        "interface", "ipv4", "set", "dnsservers",
        "name=$InterfaceAlias",
        "source=dhcp"
    )

    Clear-DnsClientCache
}

# 等待指定静态 IP 生效
function Wait-StaticIP {
    param(
        [string]$IPAddress,
        [int]$PrefixLength
    )

    for ($i = 0; $i -lt 30; $i++) {

        $state = Get-NetIPInterface `
            -InterfaceIndex $ifIndex `
            -AddressFamily IPv4

        $ip = Get-NetIPAddress `
            -InterfaceIndex $ifIndex `
            -AddressFamily IPv4 `
            -ErrorAction SilentlyContinue |
            Where-Object {
                $_.IPAddress -eq $IPAddress -and
                $_.PrefixLength -eq $PrefixLength -and
                $_.AddressState -eq "Preferred"
            } |
            Select-Object -First 1

        if ($state.Dhcp -eq "Disabled" -and $ip) {
            return $true
        }

        Start-Sleep -Seconds 1
    }

    return $false
}

# 主路由模式
function Set-MainMode {

    Write-Host "`n正在切换到主路由模式..." -ForegroundColor Cyan

    Enable-DHCP

    Write-Host "正在重新获取 DHCP 租约..."

    & ipconfig.exe /renew "$InterfaceAlias"

    $info = Get-DHCPNetworkInfo

    $dns = (
        Get-DnsClientServerAddress `
            -InterfaceIndex $ifIndex `
            -AddressFamily IPv4
    ).ServerAddresses

    Write-Host "`n主路由模式切换成功！" -ForegroundColor Green
    Write-Host "IP：$($info.IPAddress)"
    Write-Host "掩码：$(Convert-PrefixToMask $info.PrefixLength)"
    Write-Host "网关：$($info.Gateway)"
    Write-Host "DNS：$($dns -join ', ')"

    Show-Network
}

# 旁路由模式
function Set-BypassMode {

    Write-Host "`n========== 旁路由模式 ==========" -ForegroundColor Cyan

    # 每次重新获取 DHCP 地址
    Enable-DHCP

    Write-Host "`n正在重新申请 DHCP 地址..."

    & ipconfig.exe /renew "$InterfaceAlias"

    # 读取本次 DHCP 地址
    $info = Get-DHCPNetworkInfo

    $subnetMask = Convert-PrefixToMask $info.PrefixLength

    Write-Host "`n本次获取结果：" -ForegroundColor Yellow
    Write-Host "IP：$($info.IPAddress)"
    Write-Host "掩码：$subnetMask"
    Write-Host "原网关：$($info.Gateway)"

    if ($info.IPAddress -notmatch '^10\.50\.0\.\d+$') {
        throw "不属于公司网段，取消切换。"
    }

    if ($info.IPAddress -eq $BypassGateway) {
        throw "电脑 IP 与旁路由 IP 相同，存在地址冲突风险。"
    }

    try {

        Write-Host "`n正在配置静态 IP..." -ForegroundColor Cyan

        # 配置静态 IP 和旁路由网关
        Invoke-Netsh @(
            "interface", "ipv4", "set", "address",
            "name=$InterfaceAlias",
            "source=static",
            "address=$($info.IPAddress)",
            "mask=$subnetMask",
            "gateway=$BypassGateway",
            "gwmetric=1"
        )

        # 等待静态 IP 真正生效
        Write-Host "等待 Windows 完成 IP 配置..."

        $verified = Wait-StaticIP `
            -IPAddress $info.IPAddress `
            -PrefixLength $info.PrefixLength

        if (-not $verified) {
            Write-Host "当前 IP 状态：" -ForegroundColor Yellow

            Get-NetIPInterface `
                -InterfaceIndex $ifIndex `
                -AddressFamily IPv4 |
                Format-Table InterfaceAlias, Dhcp

            Get-NetIPAddress `
                -InterfaceIndex $ifIndex `
                -AddressFamily IPv4 |
                Format-Table IPAddress, PrefixLength, AddressState

            throw "静态 IP 验证失败。"
        }

        Write-Host "静态 IP 验证通过！" -ForegroundColor Green

        # 设置 DNS
        Set-DnsClientServerAddress `
            -InterfaceIndex $ifIndex `
            -ServerAddresses $BypassDNS `
            -ErrorAction Stop

        Clear-DnsClientCache

        # 等待网关生效
        $gatewayOK = $false

        for ($i = 0; $i -lt 15; $i++) {

            $route = Get-NetRoute `
                -InterfaceIndex $ifIndex `
                -DestinationPrefix "0.0.0.0/0" `
                -ErrorAction SilentlyContinue |
                Where-Object {
                    $_.NextHop -eq $BypassGateway
                }

            if ($route) {
                $gatewayOK = $true
                break
            }

            Start-Sleep -Seconds 1
        }

        if (-not $gatewayOK) {
            throw "旁路由网关验证失败。"
        }

        # 验证 DNS
        $actualDNS = (
            Get-DnsClientServerAddress `
                -InterfaceIndex $ifIndex `
                -AddressFamily IPv4
        ).ServerAddresses

        if ($actualDNS -notcontains $BypassDNS) {
            throw "旁路由 DNS 验证失败。"
        }

        Write-Host "`n旁路由模式切换成功！" -ForegroundColor Green

        Write-Host "IP：$($info.IPAddress)"
        Write-Host "掩码：$subnetMask"
        Write-Host "网关：$BypassGateway"
        Write-Host "DNS：$BypassDNS"

        Show-Network

    }
    catch {

        Write-Host "`n旁路由配置失败：$($_.Exception.Message)" -ForegroundColor Red
        Write-Host "正在恢复 DHCP..." -ForegroundColor Yellow

        try {
            Enable-DHCP
            & ipconfig.exe /renew "$InterfaceAlias"
            Write-Host "DHCP 已恢复。" -ForegroundColor Green
        }
        catch {
            Write-Host "DHCP 恢复失败，请手动恢复网络配置！" -ForegroundColor Red
        }

        throw
    }
}

# 查看网络
function Show-Network {

    Write-Host "`n========== 当前网络状态 ==========" -ForegroundColor Cyan

    Get-NetIPConfiguration -InterfaceIndex $ifIndex |
        Format-List InterfaceAlias, IPv4Address,
        IPv4DefaultGateway, DNSServer

    Get-NetIPInterface `
        -InterfaceIndex $ifIndex `
        -AddressFamily IPv4 |
        Format-Table InterfaceAlias, Dhcp, ConnectionState
}

# 菜单
while ($true) {

    Write-Host "`n======================================"
    Write-Host "       网络模式快速切换工具"
    Write-Host "======================================"
    Write-Host "  1. 切换到旁路由模式"
    Write-Host "  2. 切换到主路由模式"
    Write-Host "  3. 查看当前网络配置"
    Write-Host "  0. 退出"
    Write-Host "======================================"

    $choice = Read-Host "请输入数字"

    try {

        switch ($choice) {
            "1" { Set-BypassMode }
            "2" { Set-MainMode }
            "3" { Show-Network }
            "0" { return }
            default {
                Write-Host "无效选项！" -ForegroundColor Yellow
            }
        }
    }
    catch {
        Write-Host "`n操作未完成：$($_.Exception.Message)" -ForegroundColor Red
    }

    if ($choice -ne "0") {
        Read-Host "`n按回车返回菜单"
    }
}
