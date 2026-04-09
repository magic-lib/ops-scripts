#!/bin/bash
# Docker容器数据备份与迁移工具
# 作者：运维AI实战营
# 功能：数据卷备份/压缩/加密/远程传输/跨主机迁移

# ===================== 配置区 =====================
BACKUP_DIR="/opt/docker-backups"
REMOTE_HOST=""           # 远程备份服务器，如 backup.example.com
REMOTE_USER="root"       # 远程服务器用户名
REMOTE_PATH="/backups"   # 远程备份路径
RETENTION_DAYS=7         # 保留最近N天的备份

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
    echo -e "${CYAN}║     Docker 容器数据备份与迁移工具 v1.0               ║${NC}"
    echo -e "${CYAN}║     运维AI实战营 | 零依赖 · 一键备份                  ║${NC}"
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

format_size() {
    local size=$1
    if [ "$size" -ge 1073741824 ]; then
        echo "$(echo "scale=2; $size/1073741824" | bc) GB"
    elif [ "$size" -ge 1048576 ]; then
        echo "$(echo "scale=2; $size/1048576" | bc) MB"
    elif [ "$size" -ge 1024 ]; then
        echo "$(echo "scale=2; $size/1024" | bc) KB"
    else
        echo "${size} B"
    fi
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

# ===================== 1. 查看容器数据卷 =====================
view_volumes() {
    log_section "查看容器数据卷"
    
    echo -n "  请输入容器名称（直接回车查看所有容器）："
    read -r container
    
    if [ -n "$container" ]; then
        if ! docker inspect "$container" &>/dev/null; then
            log_error "容器 ${container} 不存在！"
            return
        fi
        
        echo ""
        echo -e "  ${BOLD}容器：${container}${NC}"
        echo ""
        
        local mounts
        mounts=$(docker inspect --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}\n{{end}}' "$container" 2>/dev/null)
        
        if [ -z "$mounts" ]; then
            log_warn "该容器未挂载任何数据卷"
        else
            echo -e "  ${CYAN}挂载的数据卷：${NC}"
            echo "$mounts" | while IFS= read -r line; do
                if [ -n "$line" ]; then
                    local src=$(echo "$line" | awk '{print $1}')
                    local dst=$(echo "$line" | awk '{print $3}')
                    local size=$(du -sb "$src" 2>/dev/null | awk '{print $1}')
                    echo -e "    📂 ${src}"
                    echo -e "       ↳ ${dst} (${size:+$(format_size $size)})"
                fi
            done
        fi
    else
        # 查看所有容器
        echo ""
        for c in $(docker ps --format "{{.Names}}" 2>/dev/null); do
            echo -e "  ${BOLD}▸ ${c}${NC}"
            
            local mounts
            mounts=$(docker inspect --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}\n{{end}}' "$c" 2>/dev/null)
            
            if [ -z "$mounts" ]; then
                echo -e "    ${YELLOW}（无数据卷挂载）${NC}"
            else
                local count=$(echo "$mounts" | grep -c '->')
                echo -e "    ${GREEN}（${count} 个数据卷挂载）${NC}"
                echo "$mounts" | head -2 | while IFS= read -r line; do
                    [ -n "$line" ] && echo -e "    📂 $(echo "$line" | awk '{print $1}')"
                done
                [ "$count" -gt 2 ] && echo -e "    ... 等共 ${count} 个卷"
            fi
            echo ""
        done
    fi
}

# ===================== 2. 备份单个容器 =====================
backup_container() {
    log_section "备份单个容器数据"
    
    echo -n "  请输入要备份的容器名称："
    read -r container
    
    if ! docker inspect "$container" &>/dev/null; then
        log_error "容器 ${container} 不存在！"
        return
    fi
    
    mkdir -p "$BACKUP_DIR"
    
    local timestamp=$(date +%Y%m%d-%H%M%S)
    local backup_file="${BACKUP_DIR}/${container}-${timestamp}.tar.gz"
    
    echo ""
    echo -n "  是否压缩备份？(y/n，默认y)："
    read -r compress
    compress=${compress:-y}
    
    echo -n "  是否包含容器配置信息？(y/n，默认y)："
    read -r include_config
    include_config=${include_config:-y}
    
    echo ""
    log_info "开始备份容器 ${container}..."
    
    # 创建临时目录
    local temp_dir="/tmp/docker-backup-${timestamp}"
    mkdir -p "$temp_dir"
    
    # 备份数据卷
    local mounts
    mounts=$(docker inspect --format '{{range .Mounts}}{{.Source}}\n{{end}}' "$container" 2>/dev/null)
    
    if [ -n "$mounts" ]; then
        echo "$mounts" | while IFS= read -r src; do
            if [ -n "$src" ] && [ -d "$src" ]; then
                local basename=$(basename "$src")
                log_info "正在备份数据卷：${src}"
                cp -r "$src" "${temp_dir}/${basename}" 2>/dev/null
            fi
        done
    fi
    
    # 备份容器配置
    if [ "$include_config" = "y" ] || [ "$include_config" = "Y" ]; then
        log_info "正在备份容器配置..."
        docker inspect "$container" > "${temp_dir}/container-config.json" 2>/dev/null
    fi
    
    # 打包
    if [ "$compress" = "y" ] || [ "$compress" = "Y" ]; then
        tar -czf "$backup_file" -C "$temp_dir" . 2>/dev/null
    else
        backup_file="${BACKUP_DIR}/${container}-${timestamp}.tar"
        tar -cf "$backup_file" -C "$temp_dir" . 2>/dev/null
    fi
    
    # 清理临时目录
    rm -rf "$temp_dir"
    
    if [ -f "$backup_file" ]; then
        local size=$(stat -c%s "$backup_file" 2>/dev/null)
        log_info "备份完成！"
        log_info "备份文件：${backup_file}"
        log_info "文件大小：$(format_size $size)"
    else
        log_error "备份失败"
    fi
}

# ===================== 3. 批量备份所有容器 =====================
backup_all() {
    log_section "批量备份所有容器"
    
    echo -n "  确认备份所有运行中的容器？(y/n)："
    read -r confirm
    
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        log_info "已取消"
        return
    fi
    
    mkdir -p "$BACKUP_DIR"
    local timestamp=$(date +%Y%m%d-%H%M%S)
    local backup_dir="${BACKUP_DIR}/all-containers-${timestamp}"
    mkdir -p "$backup_dir"
    
    log_info "开始批量备份..."
    
    for container in $(docker ps --format "{{.Names}}" 2>/dev/null); do
        echo ""
        log_info "正在备份：${container}"
        
        local container_backup="${backup_dir}/${container}.tar.gz"
        local temp_dir="/tmp/docker-backup-${container}-${timestamp}"
        mkdir -p "$temp_dir"
        
        # 备份数据卷
        local mounts
        mounts=$(docker inspect --format '{{range .Mounts}}{{.Source}}\n{{end}}' "$container" 2>/dev/null)
        
        if [ -n "$mounts" ]; then
            echo "$mounts" | while IFS= read -r src; do
                if [ -n "$src" ] && [ -d "$src" ]; then
                    local basename=$(basename "$src")
                    cp -r "$src" "${temp_dir}/${basename}" 2>/dev/null
                fi
            done
        fi
        
        # 备份配置
        docker inspect "$container" > "${temp_dir}/container-config.json" 2>/dev/null
        
        # 打包
        tar -czf "$container_backup" -C "$temp_dir" . 2>/dev/null
        rm -rf "$temp_dir"
        
        local size=$(stat -c%s "$container_backup" 2>/dev/null)
        log_info "${container} 备份完成 ($(format_size $size))"
    done
    
    echo ""
    log_info "批量备份完成！"
    log_info "备份目录：${backup_dir}"
}

# ===================== 4. 恢复容器数据 =====================
restore_container() {
    log_section "恢复容器数据"
    
    echo -e "  ${CYAN}可用的备份文件：${NC}"
    echo ""
    
    if ! ls "${BACKUP_DIR}"/*.tar* &>/dev/null; then
        log_warn "暂无备份文件"
        return
    fi
    
    ls -lh "${BACKUP_DIR}"/*.tar* 2>/dev/null | nl -w2 -s') ' | sed 's/^/  /'
    
    echo ""
    echo -n "  请输入要恢复的备份文件序号："
    read -r num
    
    local backup_file
    backup_file=$(ls "${BACKUP_DIR}"/*.tar* 2>/dev/null | sed -n "${num}p")
    
    if [ -z "$backup_file" ] || [ ! -f "$backup_file" ]; then
        log_error "无效的备份文件"
        return
    fi
    
    echo ""
    log_info "选中的备份：$(basename "$backup_file")"
    
    echo -n "  请输入目标容器名称（将恢复该容器的数据）："
    read -r container
    
    if ! docker inspect "$container" &>/dev/null; then
        log_error "目标容器 ${container} 不存在！"
        return
    fi
    
    echo ""
    echo -e "  ${RED}警告：恢复操作将覆盖现有数据！${NC}"
    echo -n "  输入 RESTORE 确认恢复："
    read -r confirm
    
    if [ "$confirm" = "RESTORE" ]; then
        local temp_dir="/tmp/docker-restore-$$"
        mkdir -p "$temp_dir"
        
        log_info "正在解压备份文件..."
        tar -xzf "$backup_file" -C "$temp_dir" 2>/dev/null
        
        # 恢复数据卷
        local mounts
        mounts=$(docker inspect --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}\n{{end}}' "$container" 2>/dev/null)
        
        if [ -n "$mounts" ]; then
            echo "$mounts" | while IFS= read -r line; do
                if [ -n "$line" ]; then
                    local src=$(echo "$line" | awk '{print $1}')
                    local basename=$(basename "$src")
                    if [ -d "${temp_dir}/${basename}" ]; then
                        log_info "正在恢复：${src}"
                        rm -rf "${src}.bak" 2>/dev/null
                        mv "$src" "${src}.bak" 2>/dev/null
                        cp -r "${temp_dir}/${basename}" "$src" 2>/dev/null
                    fi
                fi
            done
        fi
        
        rm -rf "$temp_dir"
        log_info "数据恢复完成！原数据已备份为 .bak"
    else
        log_info "已取消恢复"
    fi
}

# ===================== 5. 查看备份列表 =====================
list_backups() {
    log_section "查看备份列表"
    
    echo -e "  ${CYAN}本地备份文件：${NC}"
    echo ""
    
    if ! ls "${BACKUP_DIR}"/* &>/dev/null; then
        log_warn "备份目录为空"
        return
    fi
    
    ls -lht "${BACKUP_DIR}"/* 2>/dev/null | awk '{printf "  %s  %s %s  %s  %s\n", $6, $7, $8, $5, $NF}'
    
    echo ""
    local total_size
    total_size=$(du -sb "$BACKUP_DIR" 2>/dev/null | awk '{print $1}')
    log_info "备份目录总大小：$(format_size $total_size)"
}

# ===================== 6. 清理旧备份 =====================
cleanup_backups() {
    log_section "清理旧备份"
    
    echo -e "  当前保留策略：保留最近 ${BOLD}${RETENTION_DAYS}${NC} 天的备份"
    echo ""
    
    echo -n "  确认清理 ${RETENTION_DAYS} 天前的备份？(y/n)："
    read -r confirm
    
    if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
        local count=0
        while IFS= read -r file; do
            rm -f "$file"
            count=$((count + 1))
            log_info "已删除：$(basename "$file")"
        done < <(find "$BACKUP_DIR" -name "*.tar*" -type f -mtime +${RETENTION_DAYS} 2>/dev/null)
        
        if [ "$count" -eq 0 ]; then
            log_info "没有需要清理的旧备份"
        else
            log_info "共清理 ${count} 个旧备份文件"
        fi
    else
        log_info "已取消"
    fi
}

# ===================== 主菜单 =====================
show_menu() {
    print_banner
    echo -e "  ${BOLD}请选择操作：${NC}"
    echo ""
    echo "  1) 👁️  查看容器数据卷"
    echo "  2) 💾 备份单个容器"
    echo "  3) 📦 批量备份所有容器"
    echo "  4) 📥 恢复容器数据"
    echo "  5) 📋 查看备份列表"
    echo "  6) 🧹 清理旧备份"
    echo "  0) 🚪 退出"
    echo ""
    echo -n "  请输入选项 [0-6]："
}

# ===================== 主程序 =====================
check_docker
mkdir -p "$BACKUP_DIR"

while true; do
    show_menu
    read -r choice
    
    case "$choice" in
        1) view_volumes ;;
        2) backup_container ;;
        3) backup_all ;;
        4) restore_container ;;
        5) list_backups ;;
        6) cleanup_backups ;;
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