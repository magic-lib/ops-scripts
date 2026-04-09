#!/bin/bash
# Docker容器安全审计工具
# 作者：运维AI实战营
# 功能：特权容器/敏感挂载/端口暴露/用户权限一键审计

# ===================== 配置区 =====================
REPORT_DIR="/opt/docker-audit-reports"
REPORT_FILE="${REPORT_DIR}/audit-$(date +%Y%m%d-%H%M%S).txt"
HIGH_RISK_PORTS="22 23 3389 1433 3306 5432 6379 27017 2181 9200 8080 8443"

# 风险计数
HIGH_COUNT=0
MED_COUNT=0
INFO_COUNT=0

# ===================== 颜色定义 =====================
RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ===================== 工具函数 =====================
print_banner() {
    echo ""
    echo -e "${CYAN}╔══════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║        Docker 容器安全审计工具 v1.0                  ║${NC}"
    echo -e "${CYAN}║        运维AI实战营 | 零依赖 · 一键扫描               ║${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════╝${NC}"
    echo ""
}

log_high() {
    echo -e "${RED}[高危]${NC} $1"
    echo "[高危] $1" >> "$REPORT_FILE"
    HIGH_COUNT=$((HIGH_COUNT + 1))
}

log_med() {
    echo -e "${YELLOW}[中危]${NC} $1"
    echo "[中危] $1" >> "$REPORT_FILE"
    MED_COUNT=$((MED_COUNT + 1))
}

log_info() {
    echo -e "${GREEN}[提示]${NC} $1"
    echo "[提示] $1" >> "$REPORT_FILE"
    INFO_COUNT=$((INFO_COUNT + 1))
}

log_ok() {
    echo -e "${GREEN}[正常]${NC} $1"
    echo "[正常] $1" >> "$REPORT_FILE"
}

log_section() {
    echo ""
    echo -e "${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BOLD}${CYAN}  $1${NC}"
    echo -e "${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    echo "" >> "$REPORT_FILE"
    echo "━━━ $1 ━━━" >> "$REPORT_FILE"
    echo "" >> "$REPORT_FILE"
}

# ===================== 初始化 =====================
init_report() {
    mkdir -p "$REPORT_DIR"
    cat > "$REPORT_FILE" << EOF
Docker 容器安全审计报告
生成时间：$(date '+%Y-%m-%d %H:%M:%S')
主机名：$(hostname)
Docker版本：$(docker --version 2>/dev/null)
============================================================

EOF
}

# ===================== 检查Docker =====================
check_docker() {
    if ! command -v docker &>/dev/null; then
        echo -e "${RED}错误：未检测到 Docker，请先安装 Docker！${NC}"
        exit 1
    fi
    if ! docker info &>/dev/null; then
        echo -e "${RED}错误：Docker 服务未运行或当前用户无权限！${NC}"
        exit 1
    fi
}

# ===================== 获取容器列表 =====================
get_containers() {
    docker ps -q 2>/dev/null
}

# ===================== 1. 特权容器检测 =====================
audit_privileged() {
    log_section "1. 特权容器检测"
    local found=0
    
    for cid in $(get_containers); do
        local name=$(docker inspect --format '{{.Name}}' "$cid" | sed 's|/||')
        local privileged=$(docker inspect --format '{{.HostConfig.Privileged}}' "$cid" 2>/dev/null)
        
        if [ "$privileged" = "true" ]; then
            log_high "容器 ${name} 以【特权模式】运行，可完全访问宿主机内核！建议立即整改"
            found=1
        fi
    done
    
    [ "$found" -eq 0 ] && log_ok "未发现特权容器"
}

# ===================== 2. 危险能力检测 =====================
audit_capabilities() {
    log_section "2. 危险能力（Capability）检测"
    
    local DANGER_CAPS="SYS_ADMIN NET_ADMIN SYS_PTRACE SYS_MODULE DAC_OVERRIDE DAC_READ_SEARCH"
    local found=0
    
    for cid in $(get_containers); do
        local name=$(docker inspect --format '{{.Name}}' "$cid" | sed 's|/||')
        local caps=$(docker inspect --format '{{.HostConfig.CapAdd}}' "$cid" 2>/dev/null)
        
        if [ "$caps" != "[]" ] && [ "$caps" != "<no value>" ] && [ -n "$caps" ]; then
            for cap in $DANGER_CAPS; do
                if echo "$caps" | grep -qi "$cap"; then
                    log_high "容器 ${name} 添加了危险能力：${cap}，可能导致容器逃逸！"
                    found=1
                fi
            done
            # 非危险能力也记录
            if [ "$found" -eq 0 ]; then
                log_med "容器 ${name} 添加了额外能力：${caps}，请确认是否必要"
            fi
        fi
    done
    
    [ "$found" -eq 0 ] && log_ok "未发现危险能力配置"
}

# ===================== 3. 敏感目录挂载扫描 =====================
audit_mounts() {
    log_section "3. 敏感目录挂载扫描"
    
    local DANGER_MOUNTS="/etc /proc /sys /var/run/docker.sock /root /home /boot /dev"
    local found=0
    
    for cid in $(get_containers); do
        local name=$(docker inspect --format '{{.Name}}' "$cid" | sed 's|/||')
        local binds=$(docker inspect --format '{{range .HostConfig.Binds}}{{.}} {{end}}' "$cid" 2>/dev/null)
        
        for mount_item in $binds; do
            local src=$(echo "$mount_item" | cut -d: -f1)
            
            # 检查docker.sock（最高危）
            if echo "$src" | grep -q "docker.sock"; then
                log_high "容器 ${name} 挂载了 docker.sock！攻击者可借此完全控制宿主机 Docker！"
                found=1
                continue
            fi
            
            # 检查其他危险路径
            for danger_path in $DANGER_MOUNTS; do
                if echo "$src" | grep -q "^${danger_path}"; then
                    if echo "$src" | grep -qE "^(/etc|/proc|/sys|/root|/boot|/dev)"; then
                        log_high "容器 ${name} 挂载了高危路径：${src}"
                    else
                        log_med "容器 ${name} 挂载了敏感路径：${src}，请确认是否必要"
                    fi
                    found=1
                    break
                fi
            done
        done
    done
    
    [ "$found" -eq 0 ] && log_ok "未发现敏感目录挂载"
}

# ===================== 4. 端口暴露审计 =====================
audit_ports() {
    log_section "4. 端口暴露审计"
    local found=0
    
    for cid in $(get_containers); do
        local name=$(docker inspect --format '{{.Name}}' "$cid" | sed 's|/||')
        local ports=$(docker port "$cid" 2>/dev/null)
        
        if [ -z "$ports" ]; then
            log_info "容器 ${name} 未暴露任何端口"
            continue
        fi
        
        echo -e "  容器 ${BOLD}${name}${NC} 端口映射："
        echo "  容器 ${name} 端口映射：" >> "$REPORT_FILE"
        
        while IFS= read -r port_line; do
            local container_port=$(echo "$port_line" | awk '{print $1}')
            local host_binding=$(echo "$port_line" | awk '{print $3}')
            local host_port=$(echo "$host_binding" | cut -d: -f2)
            
            # 检查是否绑定到0.0.0.0（所有网卡）
            if echo "$host_binding" | grep -q "^0.0.0.0:"; then
                # 检查高危端口
                local is_danger=0
                for dp in $HIGH_RISK_PORTS; do
                    if [ "$host_port" = "$dp" ]; then
                        log_high "  容器 ${name} 暴露高危端口：${host_port}（${container_port}）→ 对外开放！"
                        is_danger=1
                        found=1
                        break
                    fi
                done
                if [ "$is_danger" -eq 0 ]; then
                    log_med "  容器 ${name} 端口 ${host_port} 绑定到所有网卡（0.0.0.0），建议指定IP"
                fi
            else
                log_ok "  容器 ${name} 端口 ${host_port} 绑定到指定IP（${host_binding}）"
            fi
        done <<< "$ports"
    done
}

# ===================== 5. 容器用户检查 =====================
audit_user() {
    log_section "5. 容器运行用户检查"
    local found=0
    
    for cid in $(get_containers); do
        local name=$(docker inspect --format '{{.Name}}' "$cid" | sed 's|/||')
        local user=$(docker inspect --format '{{.Config.User}}' "$cid" 2>/dev/null)
        
        if [ -z "$user" ] || [ "$user" = "root" ] || [ "$user" = "0" ]; then
            log_med "容器 ${name} 以 root 用户运行，建议通过 --user 指定非特权用户"
            found=1
        else
            log_ok "容器 ${name} 使用非 root 用户：${user}"
        fi
    done
    
    [ "$found" -eq 0 ] && log_ok "所有容器均使用非 root 用户运行"
}

# ===================== 6. 镜像来源审计 =====================
audit_images() {
    log_section "6. 镜像来源审计"
    local found=0
    
    for cid in $(get_containers); do
        local name=$(docker inspect --format '{{.Name}}' "$cid" | sed 's|/||')
        local image=$(docker inspect --format '{{.Config.Image}}' "$cid" 2>/dev/null)
        
        # 检查latest标签
        if echo "$image" | grep -q ":latest$" || ! echo "$image" | grep -q ":"; then
            log_med "容器 ${name} 使用 latest 镜像（${image}），版本不固定，有安全风险"
            found=1
        fi
        
        # 检查非官方镜像（包含多级路径）
        if echo "$image" | grep -qP "^[^/]+\.[^/]+/"; then
            log_info "容器 ${name} 使用第三方仓库镜像：${image}，请确认来源可信"
        fi
    done
    
    [ "$found" -eq 0 ] && log_ok "镜像标签配置规范"
}

# ===================== 7. 网络模式审计 =====================
audit_network() {
    log_section "7. 网络模式审计"
    local found=0
    
    for cid in $(get_containers); do
        local name=$(docker inspect --format '{{.Name}}' "$cid" | sed 's|/||')
        local net_mode=$(docker inspect --format '{{.HostConfig.NetworkMode}}' "$cid" 2>/dev/null)
        
        if [ "$net_mode" = "host" ]; then
            log_high "容器 ${name} 使用宿主机网络模式（--net=host），与宿主机共享网络栈，高危！"
            found=1
        elif [ "$net_mode" = "none" ]; then
            log_info "容器 ${name} 网络已完全隔离（--net=none）"
        else
            log_ok "容器 ${name} 使用独立网络：${net_mode}"
        fi
    done
    
    [ "$found" -eq 0 ] && log_ok "未发现使用宿主机网络模式的容器"
}

# ===================== 8. 生成汇总报告 =====================
print_summary() {
    echo ""
    echo -e "${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BOLD}${CYAN}  审计结果汇总${NC}"
    echo -e "${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    
    local total=$((HIGH_COUNT + MED_COUNT + INFO_COUNT))
    
    echo -e "  扫描容器数：${BOLD}$(docker ps -q | wc -l)${NC} 个"
    echo -e "  发现问题总数：${BOLD}${total}${NC} 项"
    echo ""
    echo -e "  ${RED}高危问题：${HIGH_COUNT} 项${NC}  （需立即处理）"
    echo -e "  ${YELLOW}中危问题：${MED_COUNT} 项${NC}  （建议尽快处理）"
    echo -e "  ${GREEN}提示信息：${INFO_COUNT} 项${NC}  （供参考）"
    echo ""
    
    if [ "$HIGH_COUNT" -gt 0 ]; then
        echo -e "  ${RED}⚠️  发现高危风险！请立即查看报告并整改！${NC}"
    elif [ "$MED_COUNT" -gt 0 ]; then
        echo -e "  ${YELLOW}⚠️  发现中危风险，建议参考报告优化配置。${NC}"
    else
        echo -e "  ${GREEN}✅  未发现高危或中危风险，安全状态良好！${NC}"
    fi
    
    echo ""
    echo -e "  📄 完整报告已保存至：${BOLD}${REPORT_FILE}${NC}"
    echo ""
    
    # 写入报告汇总
    cat >> "$REPORT_FILE" << EOF

============================================================
审计结果汇总
============================================================
扫描时间：$(date '+%Y-%m-%d %H:%M:%S')
扫描容器数：$(docker ps -q | wc -l) 个
高危问题：${HIGH_COUNT} 项
中危问题：${MED_COUNT} 项
提示信息：${INFO_COUNT} 项
============================================================
EOF
}

# ===================== 主菜单 =====================
show_menu() {
    clear
    print_banner
    echo -e "  ${BOLD}请选择操作：${NC}"
    echo ""
    echo "  1) 🔍 全量安全审计（推荐，扫描所有项目）"
    echo "  2) 🚨 仅扫描特权容器"
    echo "  3) 📂 仅扫描敏感目录挂载"
    echo "  4) 🌐 仅扫描端口暴露"
    echo "  5) 👤 仅扫描容器运行用户"
    echo "  6) 🖼️  仅扫描镜像来源"
    echo "  7) 🔗 仅扫描网络模式"
    echo "  8) 📋 查看历史报告列表"
    echo "  0) 🚪 退出"
    echo ""
    echo -n "  请输入选项 [0-8]："
}

view_reports() {
    echo ""
    echo -e "${CYAN}历史审计报告：${NC}"
    echo ""
    if [ -d "$REPORT_DIR" ] && ls "${REPORT_DIR}"/audit-*.txt &>/dev/null; then
        ls -lh "${REPORT_DIR}"/audit-*.txt | awk '{print "  "NR". "$NF" ("$5")"}'
        echo ""
        echo -n "  输入序号查看报告（回车返回）："
        read -r num
        if [ -n "$num" ]; then
            local file=$(ls "${REPORT_DIR}"/audit-*.txt 2>/dev/null | sed -n "${num}p")
            if [ -f "$file" ]; then
                cat "$file" | less
            fi
        fi
    else
        echo "  暂无历史报告"
    fi
}

# ===================== 主程序 =====================
check_docker

while true; do
    show_menu
    read -r choice
    
    case "$choice" in
        1)
            init_report
            echo ""
            echo -e "${CYAN}开始全量安全审计...${NC}"
            echo ""
            audit_privileged
            audit_capabilities
            audit_mounts
            audit_ports
            audit_user
            audit_images
            audit_network
            print_summary
            echo -n "  按回车键返回菜单..."
            read -r
            ;;
        2)
            init_report
            audit_privileged
            print_summary
            echo -n "  按回车键返回菜单..."
            read -r
            ;;
        3)
            init_report
            audit_mounts
            print_summary
            echo -n "  按回车键返回菜单..."
            read -r
            ;;
        4)
            init_report
            audit_ports
            print_summary
            echo -n "  按回车键返回菜单..."
            read -r
            ;;
        5)
            init_report
            audit_user
            print_summary
            echo -n "  按回车键返回菜单..."
            read -r
            ;;
        6)
            init_report
            audit_images
            print_summary
            echo -n "  按回车键返回菜单..."
            read -r
            ;;
        7)
            init_report
            audit_network
            print_summary
            echo -n "  按回车键返回菜单..."
            read -r
            ;;
        8)
            view_reports
            ;;
        0)
            echo ""
            echo -e "  ${GREEN}感谢使用，再见！${NC}"
            echo ""
            exit 0
            ;;
        *)
            echo -e "  ${RED}无效选项，请重新输入${NC}"
            sleep 1
            ;;
    esac
done