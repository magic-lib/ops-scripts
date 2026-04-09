#!/bin/bash
# AI+Linux实战营 | Docker日志集中收集系统
# 功能：日志汇总+搜索+归档+清理
# 适配：CentOS 7+、Ubuntu 18+

# ===================== 核心配置（可自定义） =====================
LOG_ROOT="/var/docker-logs"       # 日志统一存储目录
COLLECT_INTERVAL=60               # 日志收集间隔（秒）
ARCHIVE_TIME="00:00"              # 每天归档时间（默认凌晨）
KEEP_DAYS=7                       # 日志保留天数（默认7天）
COMPRESS_ENABLE=true              # 是否压缩归档日志（true/false）
SEARCH_LOG="/var/log/docker-log-search.log"  # 搜索操作日志

# ===================== 初始化 =====================
init() {
    # 创建目录
    mkdir -p "$LOG_ROOT/active" "$LOG_ROOT/archive"
    touch "$SEARCH_LOG"

    # 检查Docker
    if ! command -v docker &>/dev/null; then
        echo "[$(date)] ❌ Docker未安装，退出！" >> "$SEARCH_LOG"
        exit 1
    fi

    # 检查依赖（压缩需要gzip）
    if [ "$COMPRESS_ENABLE" = true ] && ! command -v gzip &>/dev/null; then
        yum install -y gzip &>/dev/null || apt install -y gzip &>/dev/null
    fi

    echo "[$(date)] ✅ Docker日志收集系统初始化完成" >> "$SEARCH_LOG"
    echo "📂 日志存储：$LOG_ROOT"
    echo "📌 保留天数：$KEEP_DAYS 天"
    echo "🔍 搜索日志：$SEARCH_LOG"
}

# ===================== 核心功能：收集所有容器日志 =====================
collect_logs() {
    local today=$(date +%Y-%m-%d)
    # 获取所有运行/停止的容器（避免漏收集）
    docker ps -a --format "{{.Names}}" | while read -r container; do
        local log_file="$LOG_ROOT/active/${container}-${today}.log"
        
        # 追加容器最新日志（避免重复）
        docker logs --since 1m "$container" 2>/dev/null >> "$log_file"
        
        # 清理空日志（避免占用空间）
        [ -f "$log_file" ] && [ ! -s "$log_file" ] && rm -f "$log_file"
    done

    echo "[$(date)] ✅ 日志收集完成，共处理 $(docker ps -a | wc -l) 个容器" >> "$SEARCH_LOG"
}

# ===================== 核心功能：按天归档日志 =====================
archive_logs() {
    local yesterday=$(date -d "1 day ago" +%Y-%m-%d)
    local archive_dir="$LOG_ROOT/archive/$yesterday"
    
    # 只在指定时间执行归档（避免重复）
    local current_time=$(date +%H:%M)
    if [ "$current_time" != "$ARCHIVE_TIME" ]; then
        return
    fi

    # 创建归档目录
    mkdir -p "$archive_dir"
    
    # 移动昨日日志到归档目录
    mv "$LOG_ROOT/active/"*"-${yesterday}.log" "$archive_dir/" 2>/dev/null
    
    # 压缩归档日志（可选）
    if [ "$COMPRESS_ENABLE" = true ]; then
        find "$archive_dir" -name "*.log" -exec gzip {} \;
    fi

    echo "[$(date)] 📦 日志归档完成：$archive_dir" >> "$SEARCH_LOG"
}

# ===================== 核心功能：清理过期日志 =====================
clean_expired_logs() {
    # 清理归档目录中超过保留天数的日志
    find "$LOG_ROOT/archive" -type d -mtime +$KEEP_DAYS -exec rm -rf {} \;
    
    # 清理搜索日志（避免过大）
    find "$SEARCH_LOG" -size +100M -exec cp /dev/null {} \;

    echo "[$(date)] 🗑️  过期日志清理完成，保留最近 $KEEP_DAYS 天" >> "$SEARCH_LOG"
}

# ===================== 核心功能：日志搜索（外部调用） =====================
search_log() {
    local keyword="$1"
    local container="$2"
    local search_time="[$(date)]"

    # 记录搜索操作
    echo "$search_time 🔍 搜索：容器=[${container:-全部}]，关键词=$keyword" >> "$SEARCH_LOG"

    # 搜索逻辑
    if [ -n "$container" ]; then
        # 搜索指定容器日志
        find "$LOG_ROOT" -name "${container}-*.log*" -exec grep -i "$keyword" {} \; >> "$SEARCH_LOG"
    else
        # 全局搜索所有容器日志
        find "$LOG_ROOT" -name "*.log*" -exec grep -i "$keyword" {} \; >> "$SEARCH_LOG"
    fi

    echo "$search_time ✅ 搜索完成，结果已写入 $SEARCH_LOG"
    echo "📝 搜索结果查看：tail -f $SEARCH_LOG"
}

# ===================== 主循环：后台收集日志 =====================
main() {
    init
    echo "✅ Docker日志集中收集系统已启动"
    
    while true; do
        collect_logs
        archive_logs
        clean_expired_logs
        sleep "$COLLECT_INTERVAL"
    done
}

# ===================== 外部调用入口（支持搜索） =====================
if [ $# -ge 1 ]; then
    case "$1" in
        search)
            search_log "$2" "$3"
            ;;
        *)
            echo "用法："
            echo "  启动收集：$0"
            echo "  搜索日志：$0 search 关键词 [容器名]"
            echo "  示例：$0 search Error my-nginx"
            exit 1
            ;;
    esac
else
    main
fi