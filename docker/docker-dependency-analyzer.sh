#!/bin/bash
# Docker容器依赖关系分析工具
# 作者：运维AI实战营
# 功能：网络依赖分析/启动顺序/循环依赖检测/拓扑图生成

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
    echo -e "${CYAN}║     Docker 容器依赖关系分析工具 v1.0                 ║${NC}"
    echo -e "${CYAN}║     运维AI实战营 | 零依赖 · 一键分析                  ║${NC}"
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

# ===================== 获取容器信息 =====================
get_container_info() {
    docker ps --format "{{.Names}}|{{.ID}}|{{.Image}}|{{.Ports}}" 2>/dev/null
}

get_container_ip() {
    local container=$1
    docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$container" 2>/dev/null
}

# ===================== 1. 容器网络连接分析 =====================
analyze_connections() {
    log_section "容器网络连接分析"
    
    log_info "正在分析容器间的网络连接..."
    echo ""
    
    local containers
    containers=$(docker ps -q 2>/dev/null)
    
    if [ -z "$containers" ]; then
        log_warn "当前没有运行中的容器"
        return
    fi
    
    # 建立IP到容器名的映射
    declare -A ip_to_container
    for cid in $containers; do
        local name ip
        name=$(docker inspect --format '{{.Name}}' "$cid" 2>/dev/null | sed 's|/||')
        ip=$(get_container_ip "$name")
        if [ -n "$ip" ]; then
            ip_to_container["$ip"]="$name"
        fi
    done
    
    # 分析每个容器的网络连接
    for cid in $containers; do
        local name
        name=$(docker inspect --format '{{.Name}}' "$cid" 2>/dev/null | sed 's|/||')
        
        echo -e "  ${BOLD}▸ ${name}${NC}"
        
        # 获取容器的网络连接（使用 ss 或 netstat）
        local connections
        connections=$(docker exec "$name" sh -c "ss -tn 2>/dev/null || netstat -tn 2>/dev/null" 2>/dev/null | grep ESTAB | awk '{print $5}' | cut -d: -f1 | sort -u)
        
        if [ -z "$connections" ]; then
            echo -e "    ${YELLOW}（暂无活跃连接）${NC}"
        else
            local found_peer=0
            while IFS= read -r peer_ip; do
                if [ -n "${ip_to_container[$peer_ip]}" ]; then
                    local peer_name=${ip_to_container[$peer_ip]}
                    echo -e "    ${GREEN}↳ 连接到：${peer_name} (${peer_ip})${NC}"
                    found_peer=1
                fi
            done <<< "$connections"
            
            if [ "$found_peer" -eq 0 ]; then
                echo -e "    ${YELLOW}（连接均为外部服务）${NC}"
            fi
        fi
        echo ""
    done
}

# ===================== 2. 依赖链路追踪 =====================
trace_dependency() {
    log_section "依赖链路追踪"
    
    echo -n "  请输入起始容器名称："
    read -r start_container
    
    if ! docker inspect "$start_container" &>/dev/null; then
        log_error "容器 ${start_container} 不存在！"
        return
    fi
    
    log_info "正在追踪 ${start_container} 的依赖链路..."
    echo ""
    
    # 简化的依赖追踪（基于环境变量中常见的依赖配置）
    local env_vars
    env_vars=$(docker inspect --format '{{range .Config.Env}}{{.}}\n{{end}}' "$start_container" 2>/dev/null)
    
    echo -e "  ${CYAN}环境变量中的依赖配置：${NC}"
    
    local found_dep=0
    
    # 检测常见的依赖配置
    if echo "$env_vars" | grep -qiE "(DB_HOST|DATABASE_URL|MYSQL_HOST|POSTGRES_HOST|REDIS_HOST|CACHE_HOST|API_URL|SERVICE_URL)"; then
        echo "$env_vars" | grep -iE "(DB_HOST|DATABASE_URL|MYSQL_HOST|POSTGRES_HOST|REDIS_HOST|CACHE_HOST|API_URL|SERVICE_URL)" | while IFS= read -r line; do
            echo -e "    ${GREEN}• ${line}${NC}"
        done
        found_dep=1
    fi
    
    # 检测链接的容器（--link）
    local links
    links=$(docker inspect --format '{{range .HostConfig.Links}}{{.}}\n{{end}}' "$start_container" 2>/dev/null)
    if [ -n "$links" ]; then
        echo ""
        echo -e "  ${CYAN}链接的容器：${NC}"
        echo "$links" | while IFS= read -r link; do
            echo -e "    ${GREEN}• ${link}${NC}"
        done
        found_dep=1
    fi
    
    if [ "$found_dep" -eq 0 ]; then
        log_warn "未检测到明显的依赖配置"
    fi
}

# ===================== 3. 启动顺序建议 =====================
startup_order() {
    log_section "启动顺序建议"
    
    log_info "根据端口和常见服务类型分析启动顺序..."
    echo ""
    
    # 定义服务优先级（数字越小越先启动）
    declare -A service_priority
    service_priority=(
        ["mysql"]=1 ["mariadb"]=1 ["postgres"]=1 ["mongodb"]=1
        ["redis"]=2 ["memcached"]=2 ["elasticsearch"]=2
        ["kafka"]=3 ["rabbitmq"]=3 ["zookeeper"]=3
        ["nginx"]=5 ["apache"]=5
        ["app"]=10 ["api"]=10 ["web"]=10
    )
    
    local containers
    containers=$(docker ps -a --format "{{.Names}}|{{.Image}}|{{.State}}" 2>/dev/null)
    
    # 创建临时文件存储排序结果
    local temp_file="/tmp/docker_startup_order_$$"
    > "$temp_file"
    
    while IFS='|' read -r name image state; do
        local priority=99
        local img_lower=$(echo "$image" | tr '[:upper:]' '[:lower:]')
        
        # 根据镜像名判断优先级
        for svc in "${!service_priority[@]}"; do
            if echo "$img_lower" | grep -q "$svc"; then
                priority=${service_priority[$svc]}
                break
            fi
        done
        
        # 根据容器名再次判断
        local name_lower=$(echo "$name" | tr '[:upper:]' '[:lower:]')
        for svc in "${!service_priority[@]}"; do
            if echo "$name_lower" | grep -q "$svc"; then
                if [ ${service_priority[$svc]} -lt $priority ]; then
                    priority=${service_priority[$svc]}
                fi
                break
            fi
        done
        
        local status_icon
        if [ "$state" = "running" ]; then
            status_icon="${GREEN}●${NC}"
        else
            status_icon="${YELLOW}○${NC}"
        fi
        
        echo "${priority}|${name}|${image}|${status_icon}" >> "$temp_file"
    done <<< "$containers"
    
    # 按优先级排序显示
    echo -e "  ${CYAN}推荐的启动顺序（基础服务 → 中间件 → 应用）：${NC}"
    echo ""
    
    local current_level=0
    sort -t'|' -k1,1n "$temp_file" | while IFS='|' read -r priority name image icon; do
        if [ "$priority" -ne "$current_level" ]; then
            current_level=$priority
            case $priority in
                1) echo -e "\n  ${BOLD}【第1层：数据存储】${NC}" ;;
                2) echo -e "\n  ${BOLD}【第2层：缓存/搜索】${NC}" ;;
                3) echo -e "\n  ${BOLD}【第3层：消息队列】${NC}" ;;
                5) echo -e "\n  ${BOLD}【第4层：网关/代理】${NC}" ;;
                10) echo -e "\n  ${BOLD}【第5层：业务应用】${NC}" ;;
                *) echo -e "\n  ${BOLD}【其他服务】${NC}" ;;
            esac
        fi
        printf "    %b %-20s (%s)\n" "$icon" "$name" "$image"
    done
    
    rm -f "$temp_file"
    
    echo ""
    log_info "启动建议：按上述层次顺序启动，每层等待服务就绪后再启动下一层"
}

# ===================== 4. 循环依赖检测 =====================
detect_cycles() {
    log_section "循环依赖检测"
    
    log_info "正在检测容器间的循环依赖..."
    echo ""
    
    # 基于 --link 参数检测循环依赖
    local containers
    containers=$(docker ps -q 2>/dev/null)
    
    declare -A depends_on
    
    # 收集依赖关系
    for cid in $containers; do
        local name
        name=$(docker inspect --format '{{.Name}}' "$cid" 2>/dev/null | sed 's|/||')
        local links
        links=$(docker inspect --format '{{range .HostConfig.Links}}{{.}}\n{{end}}' "$name" 2>/dev/null | sed 's|/.*||')
        
        if [ -n "$links" ]; then
            depends_on["$name"]="$links"
        fi
    done
    
    # 简单的循环检测
    local found_cycle=0
    for container in "${!depends_on[@]}"; do
        local deps=${depends_on[$container]}
        for dep in $deps; do
            # 检查被依赖的容器是否又依赖当前容器
            if [ -n "${depends_on[$dep]}" ]; then
                if echo "${depends_on[$dep]}" | grep -qw "$container"; then
                    echo -e "  ${RED}⚠ 发现循环依赖！${NC}"
                    echo -e "    ${container} → ${dep} → ${container}"
                    found_cycle=1
                fi
            fi
        done
    done
    
    if [ "$found_cycle" -eq 0 ]; then
        log_info "未发现明显的循环依赖"
    else
        echo ""
        log_warn "存在循环依赖的容器可能导致启动失败，建议重新设计架构"
    fi
}

# ===================== 5. 依赖拓扑图 =====================
show_topology() {
    log_section "依赖拓扑图"
    
    log_info "生成文本形式的依赖关系图..."
    echo ""
    
    local containers
    containers=$(docker ps -q 2>/dev/null)
    
    if [ -z "$containers" ]; then
        log_warn "当前没有运行中的容器"
        return
    fi
    
    echo -e "  ${CYAN}容器依赖拓扑：${NC}"
    echo ""
    echo "  ┌─────────────────────────────────────────┐"
    
    for cid in $containers; do
        local name
        name=$(docker inspect --format '{{.Name}}' "$cid" 2>/dev/null | sed 's|/||')
        local links
        links=$(docker inspect --format '{{range .HostConfig.Links}}{{.}}\n{{end}}' "$name" 2>/dev/null | sed 's|/.*||')
        
        if [ -n "$links" ]; then
            printf "  │  %-15s ◄─── " "$name"
            local first=1
            for link in $links; do
                if [ "$first" -eq 1 ]; then
                    printf "%s" "$link"
                    first=0
                else
                    printf ", %s" "$link"
                fi
            done
            printf "\n"
        else
            printf "  │  %-15s ◄─── (无依赖)\n" "$name"
        fi
    done
    
    echo "  └─────────────────────────────────────────┘"
    
    echo ""
    echo -e "  ${YELLOW}说明：◄─── 表示左侧容器依赖于右侧服务${NC}"
}

# ===================== 6. 生成启动脚本 =====================
generate_script() {
    log_section "生成启动脚本"
    
    local output_file="/opt/docker-startup-order.sh"
    
    log_info "正在生成按依赖顺序启动的脚本..."
    
    cat > "$output_file" << 'EOF'
#!/bin/bash
# Docker 容器按依赖顺序启动脚本
# 自动生成，请根据实际情况调整

echo "正在按依赖顺序启动容器..."

# 第1层：数据存储
echo "[1/5] 启动数据存储服务..."
docker start mysql 2>/dev/null || echo "mysql 不存在或已运行"
docker start postgres 2>/dev/null || echo "postgres 不存在或已运行"
docker start redis 2>/dev/null || echo "redis 不存在或已运行"
sleep 5

# 第2层：消息队列
echo "[2/5] 启动消息队列服务..."
docker start rabbitmq 2>/dev/null || echo "rabbitmq 不存在或已运行"
docker start kafka 2>/dev/null || echo "kafka 不存在或已运行"
sleep 3

# 第3层：网关/代理
echo "[3/5] 启动网关服务..."
docker start nginx 2>/dev/null || echo "nginx 不存在或已运行"
sleep 2

# 第4层：业务应用
echo "[4/5] 启动业务应用..."
# 请在此处添加业务容器
docker start app 2>/dev/null || echo "app 不存在或已运行"

echo "[5/5] 启动完成！"
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
EOF

    chmod +x "$output_file"
    
    log_info "启动脚本已生成：${output_file}"
    echo ""
    log_warn "请根据实际情况编辑脚本中的容器名称"
}

# ===================== 主菜单 =====================
show_menu() {
    print_banner
    echo -e "  ${BOLD}请选择操作：${NC}"
    echo ""
    echo "  1) 🔍 容器网络连接分析"
    echo "  2) 🔗 依赖链路追踪"
    echo "  3) 📋 启动顺序建议"
    echo "  4) 🔄 循环依赖检测"
    echo "  5) 🕸️  依赖拓扑图"
    echo "  6) 📝 生成启动脚本"
    echo "  0) 🚪 退出"
    echo ""
    echo -n "  请输入选项 [0-6]："
}

# ===================== 主程序 =====================
check_docker

while true; do
    show_menu
    read -r choice
    
    case "$choice" in
        1) analyze_connections ;;
        2) trace_dependency ;;
        3) startup_order ;;
        4) detect_cycles ;;
        5) show_topology ;;
        6) generate_script ;;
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