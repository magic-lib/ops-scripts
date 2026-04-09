#!/bin/bash
# Docker容器定时任务管理工具
# 作者：运维AI实战营
# 功能：统一管理多容器cron任务，查看/新增/删除/手动触发

# ===================== 配置区 =====================
LOG_DIR="/opt/docker-cron-logs"

# ===================== 颜色定义 =====================
RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ===================== 工具函数 =====================
print_banner() {
    clear
    echo ""
    echo -e "${CYAN}╔══════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║     Docker 容器定时任务管理工具 v1.0                 ║${NC}"
    echo -e "${CYAN}║     运维AI实战营 | 零依赖 · 一键管理                  ║${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════╝${NC}"
    echo ""
}

log_info() {
    echo -e "  ${GREEN}▶${NC} $1"
}

log_warn() {
    echo -e "  ${YELLOW}⚠${NC}  $1"
}

log_error() {
    echo -e "  ${RED}✗${NC}  $1"
}

log_section() {
    echo ""
    echo -e "${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BOLD}${CYAN}  $1${NC}"
    echo -e "${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
}

# ===================== 检查Docker =====================
check_docker() {
    if ! command -v docker &>/dev/null; then
        log_error "未检测到 Docker！"
        exit 1
    fi
    if ! docker info &>/dev/null; then
        log_error "Docker 服务未运行！"
        exit 1
    fi
}

# ===================== 检查容器是否有cron =====================
check_cron() {
    local container=$1
    if docker exec "$container" which crontab &>/dev/null; then
        return 0
    elif docker exec "$container" test -f /etc/crontab &>/dev/null; then
        return 0
    else
        return 1
    fi
}

# ===================== 获取容器列表 =====================
list_containers() {
    docker ps --format "{{.Names}}" 2>/dev/null
}

# ===================== 1. 查看容器定时任务 =====================
view_cron() {
    log_section "查看容器定时任务"
    
    echo -n "  请输入容器名称（直接回车查看所有容器）："
    read -r container
    
    if [ -n "$container" ]; then
        if ! docker inspect "$container" &>/dev/null; then
            log_error "容器 ${container} 不存在！"
            return
        fi
        
        echo ""
        echo -e "  ${BOLD}容器：${container}${NC}"
        
        if ! check_cron "$container"; then
            log_warn "该容器未安装 cron 工具"
            return
        fi
        
        local crons
        crons=$(docker exec "$container" crontab -l 2>/dev/null)
        
        if [ -z "$crons" ]; then
            log_info "该容器暂无定时任务"
        else
            echo ""
            echo "$crons" | nl -w2 -s') ' | sed 's/^/  /'
        fi
        
        # 检查cron服务状态
        local cron_status
        cron_status=$(docker exec "$container" pgrep cron 2>/dev/null)
        echo ""
        if [ -n "$cron_status" ]; then
            log_info "cron 服务运行中（PID: ${cron_status}）"
        else
            log_warn "cron 服务未运行！"
        fi
    else
        # 查看所有容器
        echo ""
        for c in $(list_containers); do
            echo -e "  ${BOLD}▸ ${c}${NC}"
            
            if ! check_cron "$c"; then
                echo -e "    ${YELLOW}（未安装 cron）${NC}"
                continue
            fi
            
            local crons
            crons=$(docker exec "$c" crontab -l 2>/dev/null | grep -v '^#' | grep -v '^$')
            
            if [ -z "$crons" ]; then
                echo -e "    ${GREEN}（无定时任务）${NC}"
            else
                local count
                count=$(echo "$crons" | wc -l)
                echo -e "    ${GREEN}（${count} 个定时任务）${NC}"
                echo "$crons" | head -3 | sed 's/^/    /'
                [ "$count" -gt 3 ] && echo -e "    ... 等共 ${count} 个任务"
            fi
            echo ""
        done
    fi
}

# ===================== 2. 新增定时任务 =====================
add_cron() {
    log_section "新增定时任务"
    
    echo -n "  请输入目标容器名称："
    read -r container
    
    if ! docker inspect "$container" &>/dev/null; then
        log_error "容器 ${container} 不存在！"
        return
    fi
    
    if ! check_cron "$container"; then
        log_warn "该容器未安装 cron，请先安装："
        echo "    Alpine: apk add --no-cache dcron"
        echo "    Debian/Ubuntu: apt-get update && apt-get install -y cron"
        echo "    CentOS: yum install -y cronie"
        return
    fi
    
    echo ""
    echo -e "  ${CYAN}请设置定时任务（格式：分 时 日 月 周 命令）${NC}"
    echo -e "  ${CYAN}示例：0 2 * * * /app/backup.sh${NC}"
    echo ""
    echo -n "  分钟 (0-59, *): "
    read -r min
    echo -n "  小时 (0-23, *): "
    read -r hour
    echo -n "  日期 (1-31, *): "
    read -r day
    echo -n "  月份 (1-12, *): "
    read -r month
    echo -n "  星期 (0-7, *): "
    read -r week
    echo -n "  执行命令: "
    read -r cmd
    
    # 构建cron表达式
    local cron_expr="${min} ${hour} ${day} ${month} ${week} ${cmd}"
    
    echo ""
    echo -e "  ${CYAN}即将添加的定时任务：${NC}"
    echo -e "  ${BOLD}${cron_expr}${NC}"
    echo ""
    echo -n "  确认添加？(y/n): "
    read -r confirm
    
    if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
        # 获取现有crontab
        local current_cron
        current_cron=$(docker exec "$container" crontab -l 2>/dev/null)
        
        # 添加新任务
        if [ -z "$current_cron" ]; then
            echo "$cron_expr" | docker exec -i "$container" crontab - 2>/dev/null
        else
            (echo "$current_cron"; echo "$cron_expr") | docker exec -i "$container" crontab - 2>/dev/null
        fi
        
        if [ $? -eq 0 ]; then
            log_info "定时任务添加成功！"
            
            # 检查cron服务
            local cron_pid
            cron_pid=$(docker exec "$container" pgrep cron 2>/dev/null)
            if [ -z "$cron_pid" ]; then
                log_warn "cron 服务未运行，请手动启动："
                echo "    docker exec ${container} crond -f &"
            fi
        else
            log_error "添加失败，请检查权限或cron格式"
        fi
    else
        log_info "已取消"
    fi
}

# ===================== 3. 删除定时任务 =====================
delete_cron() {
    log_section "删除定时任务"
    
    echo -n "  请输入容器名称："
    read -r container
    
    if ! docker inspect "$container" &>/dev/null; then
        log_error "容器 ${container} 不存在！"
        return
    fi
    
    local crons
    crons=$(docker exec "$container" crontab -l 2>/dev/null)
    
    if [ -z "$crons" ]; then
        log_info "该容器暂无定时任务"
        return
    fi
    
    echo ""
    echo -e "  ${CYAN}当前定时任务列表：${NC}"
    echo ""
    echo "$crons" | nl -w2 -s') ' | sed 's/^/  /'
    echo ""
    echo -n "  请输入要删除的任务序号（直接回车取消）："
    read -r num
    
    if [ -z "$num" ]; then
        log_info "已取消"
        return
    fi
    
    # 删除指定行
    local new_cron
    new_cron=$(echo "$crons" | sed "${num}d")
    
    echo ""
    echo -e "  ${RED}警告：此操作不可恢复！${NC}"
    echo -n "  输入 DELETE 确认删除："
    read -r confirm
    
    if [ "$confirm" = "DELETE" ]; then
        echo "$new_cron" | docker exec -i "$container" crontab - 2>/dev/null
        if [ $? -eq 0 ]; then
            log_info "定时任务删除成功！"
        else
            log_error "删除失败"
        fi
    else
        log_info "已取消删除"
    fi
}

# ===================== 4. 手动触发执行 =====================
run_cron_now() {
    log_section "手动触发定时任务"
    
    echo -n "  请输入容器名称："
    read -r container
    
    if ! docker inspect "$container" &>/dev/null; then
        log_error "容器 ${container} 不存在！"
        return
    fi
    
    local crons
    crons=$(docker exec "$container" crontab -l 2>/dev/null | grep -v '^#' | grep -v '^$')
    
    if [ -z "$crons" ]; then
        log_info "该容器暂无定时任务"
        return
    fi
    
    echo ""
    echo -e "  ${CYAN}选择要执行的任务：${NC}"
    echo ""
    echo "$crons" | nl -w2 -s') ' | sed 's/^/  /'
    echo ""
    echo -n "  请输入任务序号："
    read -r num
    
    local cmd
    cmd=$(echo "$crons" | sed -n "${num}p" | awk '{for(i=6;i<=NF;i++) printf "%s ", $i}')
    
    if [ -z "$cmd" ]; then
        log_error "无效的任务序号"
        return
    fi
    
    echo ""
    echo -e "  ${CYAN}即将执行命令：${NC}${cmd}"
    echo ""
    echo -n "  确认执行？(y/n): "
    read -r confirm
    
    if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
        echo -e "  ${CYAN}执行输出：${NC}"
        echo "  ──────────────────────────────"
        docker exec "$container" sh -c "$cmd" 2>&1 | sed 's/^/  /'
        echo "  ──────────────────────────────"
        echo ""
        log_info "执行完成"
    else
        log_info "已取消"
    fi
}

# ===================== 5. 启动/重启cron服务 =====================
manage_cron_service() {
    log_section "管理 cron 服务"
    
    echo -n "  请输入容器名称："
    read -r container
    
    if ! docker inspect "$container" &>/dev/null; then
        log_error "容器 ${container} 不存在！"
        return
    fi
    
    if ! check_cron "$container"; then
        log_warn "该容器未安装 cron 工具"
        return
    fi
    
    local cron_pid
    cron_pid=$(docker exec "$container" pgrep cron 2>/dev/null)
    
    echo ""
    if [ -n "$cron_pid" ]; then
        echo -e "  cron 服务状态：${GREEN}运行中（PID: ${cron_pid}）${NC}"
        echo ""
        echo "  1) 重启 cron 服务"
        echo "  2) 停止 cron 服务"
        echo "  0) 返回"
        echo ""
        echo -n "  请选择："
        read -r choice
        
        case "$choice" in
            1)
                docker exec "$container" pkill cron 2>/dev/null
                docker exec "$container" crond 2>/dev/null
                log_info "cron 服务已重启"
                ;;
            2)
                docker exec "$container" pkill cron 2>/dev/null
                log_info "cron 服务已停止"
                ;;
        esac
    else
        echo -e "  cron 服务状态：${YELLOW}未运行${NC}"
        echo ""
        echo -n "  是否启动 cron 服务？(y/n): "
        read -r confirm
        
        if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
            docker exec "$container" crond 2>/dev/null
            if [ $? -eq 0 ]; then
                log_info "cron 服务已启动"
            else
                log_error "启动失败，请检查容器内是否有 crond 命令"
            fi
        fi
    fi
}

# ===================== 主菜单 =====================
show_menu() {
    print_banner
    echo -e "  ${BOLD}请选择操作：${NC}"
    echo ""
    echo "  1) 👁️  查看容器定时任务"
    echo "  2) ➕ 新增定时任务"
    echo "  3) 🗑️  删除定时任务"
    echo "  4) ▶️  手动触发执行"
    echo "  5) 🔄 管理 cron 服务（启动/重启/停止）"
    echo "  0) 🚪 退出"
    echo ""
    echo -n "  请输入选项 [0-5]："
}

# ===================== 主程序 =====================
check_docker
mkdir -p "$LOG_DIR"

while true; do
    show_menu
    read -r choice
    
    case "$choice" in
        1) view_cron ;;
        2) add_cron ;;
        3) delete_cron ;;
        4) run_cron_now ;;
        5) manage_cron_service ;;
        0)
            echo ""
            log_info "感谢使用，再见！"
            echo ""
            exit 0
            ;;
        *)
            log_error "无效选项，请重新输入"
            sleep 1
            ;;
    esac
    
    echo ""
    echo -n "  按回车键返回菜单..."
    read -r
done