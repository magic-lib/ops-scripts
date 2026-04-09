#!/bin/bash
# Docker Compose 一键运维工具
# 版本: 1.0 | 环境: 64位Linux + Docker + docker-compose

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

COMPOSE_DIRS="${COMPOSE_DIRS:-/opt/compose /root/compose /srv/compose}"
SCAN_DEPTH="${SCAN_DEPTH:-3}"

log_info()  { echo -e "${GREEN}[✓]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[⚠]${NC} $1"; }
log_error() { echo -e "${RED}[✗]${NC} $1"; }
log_title() { echo -e "\n${BOLD}${CYAN}▶ $1${NC}"; }
log_sub()   { echo -e "  ${CYAN}►${NC} $1"; }

# ===================== 1. 扫描所有compose项目 =====================
scan_projects() {
  log_title "扫描 docker-compose 项目"
  local found=0
  local project_dirs=()

  for dir in $COMPOSE_DIRS; do
    [ ! -d "$dir" ] && continue
    while IFS= read -r yaml; do
      local proj_dir
      proj_dir=$(dirname "$yaml")
      local proj_name
      proj_name=$(basename "$proj_dir")
      if [ -f "$yaml" ] && [ ! -d "${proj_dir}/.ignore" ]; then
        project_dirs+=("$proj_dir|$proj_name")
        found=$((found + 1))
      fi
    done < <(find "$dir" -maxdepth "$SCAN_DEPTH" -name "docker-compose.yml" -o -name "docker-compose.yaml" 2>/dev/null)
  done

  if [ "$found" -eq 0 ]; then
    log_warn "未找到任何 docker-compose 项目"
    log_info "请设置 COMPOSE_DIRS 环境变量指定扫描路径，"
    log_info "如：export COMPOSE_DIRS=\"/opt/compose /root/myapp /srv/project\""
    return 1
  fi

  log_info "共发现 $found 个项目："
  echo ""
  local idx=1
  declare -A PROJ_MAP
  for entry in "${project_dirs[@]}"; do
    local pdir="${entry%%|*}"
    local pname="${entry##|*}"
    PROJ_MAP[$idx]="$pdir"
    echo -e "  ${BOLD}${CYAN}[$idx]${NC}  $pname  ${YELLOW}($pdir)${NC}"
    idx=$((idx + 1))
  done
  echo ""
  echo "${#PROJ_MAP[@]}" > /tmp/compose_proj_count
  for i in "${!PROJ_MAP[@]}"; do echo "${PROJ_MAP[$i]}" > /tmp/compose_proj_$i; done
  return 0
}

# ===================== 2. 解析依赖顺序 =====================
parse_deps() {
  local yaml="$1"
  local svc="$2"
  # 提取 depends_on 中的服务名
  grep -A 10 "^  $svc:" "$yaml" 2>/dev/null | grep -E "^\s+- " | awk '{print $3}' | tr -d '"'"'"'"'"'"' '
}

# ===================== 3. 拓扑排序（启动顺序） =====================
topo_sort() {
  local yaml="$1"
  local services
  services=$(docker-compose -f "$yaml" config --services 2>/dev/null)
  [ -z "$services" ] && return

  local sorted=""
  local visited=""
  local temp_mark=""

  resolve_deps() {
    local s="$1"
    echo "$temp_mark" | grep -q "|$s|" && { log_error "检测到循环依赖：$s"; return 1; }
    echo "$visited" | grep -qw "$s" && return 0
    temp_mark="${temp_mark}|${s}|"
    local deps
    deps=$(parse_deps "$yaml" "$s")
    for d in $deps; do
      resolve_deps "$d" || return 1
    done
    temp_mark=$(echo "$temp_mark" | sed "s/|${s}|/|/")
    visited="$visited $s"
    sorted="$sorted $s"
  }

  for svc in $services; do
    resolve_deps "$svc" || break
  done
  echo "$sorted"
}

# ===================== 4. 打印拓扑图 =====================
print_topology() {
  local yaml="$1"
  local proj_name
  proj_name=$(basename "$(dirname "$yaml")")

  log_title "服务依赖拓扑图 - $proj_name"

  local services
  services=$(docker-compose -f "$yaml" config --services 2>/dev/null)
  [ -z "$services" ] && { log_error "无法读取服务列表"; return; }

  echo ""
  echo -e "  ${BOLD}┌─────────────────────────────────────┐${NC}"
  echo -e "  ${BOLD}│${NC}      $proj_name 服务依赖拓扑图      ${BOLD}│${NC}"
  echo -e "  ${BOLD}└─────────────────────────────────────┘${NC}"
  echo ""

  # 按层级分组
  local level0 level1 level2 level3 level4
  level0=$(docker-compose -f "$yaml" config --services 2>/dev/null | while read s; do
    grep -q "depends_on" "$yaml" || echo "$s"
    ! grep -A 10 "^  $s:" "$yaml" 2>/dev/null | grep -qE "^\s+- "; echo "$s"
  done 2>/dev/null)

  for svc in $services; do
    local deps
    deps=$(parse_deps "$yaml" "$svc")
    local dep_count
    dep_count=$(echo "$deps" | wc -w)
    case "$dep_count" in
      0) level0="${level0} $svc" ;;
      1) level1="${level1} $svc" ;;
      2) level2="${level2} $svc" ;;
      *) level3="${level3} $svc" ;;
    esac
  done

  print_level() {
    local label="$1"; shift
    [ -z "$*" ] && return
    printf "  %-12s'-> %s\n" "$label" "$*"
  }

  print_level "【第1层-基础】"   $level0
  print_level "【第2层-依赖】"   $level1
  print_level "【第3层-中间】"   $level2
  print_level "【第4层-应用】"   $level3
  print_level "【第5层-网关】"   $level4

  echo ""
  log_info "推荐启动顺序：$(topo_sort "$yaml")"
}

# ===================== 5. 状态总览 =====================
show_status() {
  log_title "所有项目状态总览"
  local found_proj=0

  for dir in $COMPOSE_DIRS; do
    [ ! -d "$dir" ] && continue
    while IFS= read -r yaml; do
      local proj_dir
      proj_dir=$(dirname "$yaml")
      local proj_name
      proj_name=$(basename "$proj_dir")
      local cd "$proj_dir" 2>/dev/null
      local running stopped
      running=$(docker-compose -f "$yaml" ps --format json 2>/dev/null | grep -c '"State":"running"' || echo 0)
      stopped=$(docker-compose -f "$yaml" ps --format json 2>/dev/null | grep -c '"State":"exited"' || echo 0)
      found_proj=$((found_proj + 1))
      echo -e "  ${BOLD}[$proj_name]${NC}  ${GREEN}运行中: $running${NC}  ${YELLOW}已停止: $stopped${NC}  ${CYAN}$yaml${NC}"
    done < <(find "$dir" -maxdepth "$SCAN_DEPTH" -name "docker-compose.yml" -o -name "docker-compose.yaml" 2>/dev/null)
  done

  [ "$found_proj" -eq 0 ] && log_warn "未找到任何 docker-compose 项目"
}

# ===================== 6. 一键启动 =====================
compose_up() {
  local yaml="$1"
  local force_recreate="${2:-}"
  local proj_name
  proj_name=$(basename "$(dirname "$yaml")")

  log_title "启动项目：$proj_name"

  local sorted
  sorted=$(topo_sort "$yaml")
  [ -z "$sorted" ] && sorted=$(docker-compose -f "$yaml" config --services 2>/dev/null)

  log_info "将按以下顺序启动：$sorted"

  local cd_dir
  cd_dir=$(dirname "$yaml")
  cd "$cd_dir"

  for svc in $sorted; do
    echo -n "  启动 $svc ... "
    if docker-compose -f "$yaml" start "$svc" &>/dev/null; then
      # 如果服务未启动，则执行 up -d
      docker-compose -f "$yaml" up -d --no-recreate "$svc" &>/dev/null \
        || docker-compose -f "$yaml" up -d "$svc" &>/dev/null
      log_info "$svc ✓"
    else
      docker-compose -f "$yaml" up -d "$svc" &>/dev/null
      echo -e "${GREEN}✓${NC}"
    fi
  done

  sleep 2
  local running
  running=$(docker-compose -f "$yaml" ps --format json 2>/dev/null | grep -c '"State":"running"' || echo 0)
  log_info "启动完成！$running / $(docker-compose -f "$yaml" config --services 2>/dev/null | wc -l) 服务运行中"
}

# ===================== 7. 一键停止 =====================
compose_down() {
  local yaml="$1"
  local proj_name
  proj_name=$(basename "$(dirname "$yaml")")

  log_title "停止项目：$proj_name"

  local cd_dir
  cd_dir=$(dirname "$yaml")
  cd "$cd_dir"

  docker-compose -f "$yaml" down --remove-orphans &>/dev/null
  if [ $? -eq 0 ]; then
    log_info "项目已停止，容器已清理"
  else
    log_error "停止失败，请检查日志"
  fi
}

# ===================== 8. 批量重启 =====================
compose_restart() {
  local yaml="$1"
  local svc_name="${2:-}"
  local proj_name
  proj_name=$(basename "$(dirname "$yaml")")

  log_title "重启项目：$proj_name"
  [ -n "$svc_name" ] && log_info "精确重启服务：$svc_name"

  local cd_dir
  cd_dir=$(dirname "$yaml")
  cd "$cd_dir"

  if [ -n "$svc_name" ]; then
    docker-compose -f "$yaml" restart "$svc_name" &>/dev/null
    log_info "服务 $svc_name 已重启"
  else
    docker-compose -f "$yaml" restart &>/dev/null
    log_info "所有服务已重启"
  fi
}

# ===================== 9. 健康检测 =====================
health_check() {
  local yaml="$1"
  local proj_name
  proj_name=$(basename "$(dirname "$yaml")")

  log_title "健康状态检测 - $proj_name"

  local cd_dir
  cd_dir=$(dirname "$yaml")
  cd "$cd_dir"

  local services
  services=$(docker-compose -f "$yaml" config --services 2>/dev/null)
  local healthy=0 unhealthy=0

  for svc in $services; do
    local state
    state=$(docker-compose -f "$yaml" ps --services-with-health "$svc" 2>/dev/null | grep "^$svc$" -A1 | tail -1 | awk '{print $NF}')
    [ -z "$state" ] && state="unknown"

    case "$state" in
      running|healthy)
        echo -e "  ${GREEN}✓ $svc${NC}  [${GREEN}$state${NC}]"
        healthy=$((healthy + 1))
        ;;
      exited|dead)
        echo -e "  ${RED}✗ $svc${NC}  [${RED}$state${NC}]"
        unhealthy=$((unhealthy + 1))
        ;;
      *)
        echo -e "  ${YELLOW}? $svc${NC}  [${YELLOW}$state${NC}]"
        unhealthy=$((unhealthy + 1))
        ;;
    esac
  done

  echo ""
  log_info "健康：$healthy / $((healthy + unhealthy))"
  [ "$unhealthy" -gt 0 ] && log_error "$unhealthy 个服务异常，请检查！"
}

# ===================== 10. 日志聚合 =====================
show_logs() {
  local yaml="$1"
  local lines="${2:-50}"
  local proj_name
  proj_name=$(basename "$(dirname "$yaml")")

  log_title "聚合日志 - $proj_name (最近 $lines 行)"

  local cd_dir
  cd_dir=$(dirname "$yaml")
  cd "$cd_dir"

  local services
  services=$(docker-compose -f "$yaml" config --services 2>/dev/null)

  for svc in $services; do
    echo -e "\n  ${BOLD}=== $svc ===${NC}"
    docker-compose -f "$yaml" logs --tail="$lines" "$svc" 2>/dev/null | tail -5 | while IFS= read -r line; do
      if echo "$line" | grep -qiE "error|fail|panic|exception"; then
        echo -e "  ${RED}► $line${NC}"
      else
        echo -e "  $line"
      fi
    done
  done
}

# ===================== 11. 交互式Shell =====================
enter_shell() {
  local yaml="$1"
  log_title "进入容器交互式Shell"

  local cd_dir
  cd_dir=$(dirname "$yaml")
  cd "$cd_dir"

  local services
  services=$(docker-compose -f "$yaml" config --services 2>/dev/null | tr '\n' '|')

  echo "可用服务：${services//|/  }"
  read -rp "请输入服务名称：" svc_name

  if [ -z "$svc_name" ]; then
    log_error "服务名不能为空"
    return 1
  fi

  docker-compose -f "$yaml" exec -it "$svc_name" /bin/bash || \
    docker-compose -f "$yaml" exec -it "$svc_name" /bin/sh
}

# ===================== 12. 批量清理已停止 =====================
cleanup_stopped() {
  log_title "清理已停止的容器"
  local count
  count=$(docker ps -a --filter "status=exited" --format "{{.ID}}" | wc -l)
  if [ "$count" -eq 0 ]; then
    log_info "没有已停止的容器需要清理"
    return
  fi
  log_warn "发现 $count 个已停止容器"
  read -rp "确认清理? 输入 YES 确认: " confirm
  [ "$confirm" = "YES" ] || { log_info "已取消"; return; }
  docker container prune -f &>/dev/null
  log_info "清理完成！"
}

# ===================== 主菜单 =====================
show_menu() {
  echo -e "${BOLD}${BLUE}"
  echo "╔════════════════════════════════════════════════════╗"
  echo "║       Docker Compose 一键运维工具  v1.0             ║"
  echo "╠════════════════════════════════════════════════════╣"
  echo "║  1. 扫描项目并选择操作                              ║"
  echo "║  2. 全部项目状态总览                               ║"
  echo "║  3. 批量清理已停止容器                             ║"
  echo "║  0. 退出                                           ║"
  echo "╚════════════════════════════════════════════════════╝"
  echo -e "${NC}"
  echo -e "  当前扫描路径: ${CYAN}$COMPOSE_DIRS${NC}"
  echo ""
}

show_proj_menu() {
  local yaml="$1"
  local proj_name
  proj_name=$(basename "$(dirname "$yaml")")
  echo -e "${BOLD}${BLUE}"
  echo "╔════════════════════════════════════════════════════╗"
  echo "║       项目运维: $proj_name"
  echo "╠════════════════════════════════════════════════════╣"
  echo "║  1. 一键启动（按依赖顺序）                         ║"
  echo "║  2. 一键停止                                       ║"
  echo "║  3. 批量重启                                       ║"
  echo "║  4. 健康状态检测                                   ║"
  echo "║  5. 查看服务拓扑图                                 ║"
  echo "║  6. 聚合日志（最近50行）                          ║"
  echo "║  7. 聚合日志（最近200行）                         ║"
  echo "║  8. 进入容器Shell                                 ║"
  echo "║  9. 查看docker-compose.yaml                       ║"
  echo "║  0. 返回                                           ║"
  echo "╚════════════════════════════════════════════════════╝"
  echo -e "${NC}"
}

# ===================== 主入口 =====================
main() {
  while true; do
    show_menu
    read -rp "请选择操作 [0-3]: " main_choice
    case "$main_choice" in
      1)
        scan_projects || continue
        local proj_count
        proj_count=$(cat /tmp/compose_proj_count 2>/dev/null || echo 0)
        [ "$proj_count" -eq 0 ] && continue

        read -rp "请选择项目编号 [1-$proj_count]: " proj_idx
        [ -z "$proj_idx" ] && { log_error "无效选择"; continue; }
        local selected_yaml
        selected_yaml=$(cat /tmp/compose_proj_$proj_idx 2>/dev/null)
        [ -z "$selected_yaml" ] || [ ! -f "$selected_yaml/docker-compose.yml" ] && \
          [ ! -f "$selected_yaml/docker-compose.yaml" ] && { log_error "无效项目"; continue; }

        # 找实际的yaml文件
        [ -f "$selected_yaml/docker-compose.yml" ] && selected_yaml="$selected_yaml/docker-compose.yml"
        [ -f "$selected_yaml/docker-compose.yaml" ] && selected_yaml="$selected_yaml/docker-compose.yaml"

        while true; do
          show_proj_menu "$selected_yaml"
          read -rp "请选择操作 [0-9]: " proj_choice
          case "$proj_choice" in
            1) compose_up    "$selected_yaml" ;;
            2) compose_down  "$selected_yaml" ;;
            3) compose_restart "$selected_yaml" ;;
            4) health_check  "$selected_yaml" ;;
            5) print_topology "$selected_yaml" ;;
            6) show_logs     "$selected_yaml" 50 ;;
            7) show_logs     "$selected_yaml" 200 ;;
            8) enter_shell   "$selected_yaml" ;;
            9) cat "$selected_yaml" | head -60 ;;
            0) break ;;
            *) log_error "无效选项" ;;
          esac
          echo ""
          read -rp "按回车继续..." _
        done
        ;;
      2)
        show_status
        ;;
      3)
        cleanup_stopped
        ;;
      0)
        log_info "再见！"
        exit 0
        ;;
      *)
        log_error "无效选项"
        ;;
    esac
    echo ""
  done
}

# 支持命令行直接指定 yaml 路径
if [ -n "$1" ] && [ -f "$1" ]; then
  if [ -n "$2" ]; then
    case "$2" in
      up)      compose_up      "$1" ;;
      down)    compose_down    "$1" ;;
      restart) compose_restart "$1" ;;
      health)  health_check    "$1" ;;
      topo)    print_topology  "$1" ;;
      logs)    show_logs       "$1" ;;
      *)       echo "用法: $0 <yaml> [up|down|restart|health|topo|logs]" ;;
    esac
  else
    show_proj_menu "$1"
  fi
else
  main
fi