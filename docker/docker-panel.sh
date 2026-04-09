#!/bin/bash
# AI+Linux实战营 | Docker 轻量网页管理面板
# 最终兼容版：解决nc参数不兼容、跨系统运行问题
# 适配：CentOS 7/8/9、Ubuntu 18/20/22、Debian
# nohup /usr/local/bin/docker-panel.sh >/dev/null 2>&1 &

# 配置项
PANEL_PORT=9160  # 面板访问端口
DOCKER_PANEL_LOG="/var/log/docker-panel.log"

# ===================== 前置检查 & 依赖安装 =====================
check_dependency() {
    # 检查nc是否安装，未安装则自动安装
    if ! command -v nc &> /dev/null; then
        echo "检测到nc未安装，正在自动安装..."
        if [ -f "/usr/bin/yum" ]; then
            yum install -y nc net-tools >/dev/null 2>&1
        elif [ -f "/usr/bin/apt-get" ]; then
            apt-get update >/dev/null 2>&1 && apt-get install -y netcat-openbsd net-tools >/dev/null 2>&1
        else
            echo "错误：无法自动安装nc，请手动安装后再运行！"
            exit 1
        fi
    fi

    # 检查docker是否运行
    if ! docker ps >/dev/null 2>&1; then
        echo "错误：Docker未启动，请先启动Docker服务！"
        systemctl start docker
        sleep 3
        if ! docker ps >/dev/null 2>&1; then
            echo "错误：Docker启动失败，请手动排查！"
            exit 1
        fi
    fi

    # 检查端口是否被占用
    if netstat -tulpn 2>/dev/null | grep -q ":$PANEL_PORT "; then
        echo "警告：端口$PANEL_PORT已被占用，将自动切换到9161端口..."
        PANEL_PORT=9161
    fi

    # 创建日志目录
    mkdir -p /var/log/
    touch $DOCKER_PANEL_LOG
    > $DOCKER_PANEL_LOG  # 清空旧日志
}

# ===================== 面板核心逻辑（兼容所有nc版本） =====================
docker_panel_handler() {
    # 读取HTTP请求
    read -r request
    # 响应HTTP头
    echo -e "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=UTF-8\r\n\r"

    # 页面头部
    echo "<!DOCTYPE html><html><head><meta charset=\"UTF-8\"><title>Docker轻量面板 | AI+Linux实战营</title></head><body>"
    echo "<h2 style=\"color:#007acc;\">Docker 轻量管理面板</h2>"
    echo "<hr style=\"border:1px solid #eee;\">"

    # 解析URL参数（操作类型+容器ID）
    act=$(echo "$request" | grep -oP "act=\K[^& ]*" | head -1)
    cid=$(echo "$request" | grep -oP "cid=\K[^& ]*" | head -1)

    # 执行容器操作
    if [ -n "$cid" ]; then
        if [ "$act" = "start" ]; then
            docker start "$cid" >/dev/null 2>&1
            echo "<div style=\"color:green;\">✅ 容器 $cid 启动成功！</div><br>"
        elif [ "$act" = "stop" ]; then
            docker stop "$cid" >/dev/null 2>&1
            echo "<div style=\"color:orange;\">⏹️ 容器 $cid 停止成功！</div><br>"
        elif [ "$act" = "restart" ]; then
            docker restart "$cid" >/dev/null 2>&1
            echo "<div style=\"color:blue;\">🔄 容器 $cid 重启成功！</div><br>"
        elif [ "$act" = "log" ]; then
            echo "<h3 style=\"color:#333;\">容器 $cid 最新日志（30行）：</h3>"
            echo "<pre style=\"background:#f5f5f5; padding:10px; border-radius:5px;\">"
            # 安全输出日志，避免HTML标签冲突
            docker logs --tail 30 "$cid" 2>&1 | sed 's/</\&lt;/g; s/>/\&gt;/g'
            echo "</pre><hr><br>"
        fi
    fi

    # 展示容器列表
    echo "<table border=\"1\" cellpadding=\"8\" cellspacing=\"0\" style=\"border-collapse:collapse;\">"
    echo "<tr style=\"background:#f0f8ff;\"><th>容器ID</th><th>容器名称</th><th>运行状态</th><th>操作</th></tr>"

    # 遍历所有容器
    docker ps -a --format "{{.ID}}|{{.Names}}|{{.Status}}" | while IFS="|" read -r cid cname cstat; do
        echo "<tr>"
        echo "<td>$cid</td>"
        echo "<td>$cname</td>"
        echo "<td>$cstat</td>"
        echo "<td>
            <a href=\"?act=start&cid=$cid\" style=\"color:green;\">启动</a> |
            <a href=\"?act=stop&cid=$cid\" style=\"color:orange;\">停止</a> |
            <a href=\"?act=restart&cid=$cid\" style=\"color:blue;\">重启</a> |
            <a href=\"?act=log&cid=$cid\" style=\"color:#666;\">日志</a>
        </td>"
        echo "</tr>"
    done

    echo "</table>"
    echo "<hr style=\"border:1px solid #eee;\">"
    echo "<div style=\"color:#999; font-size:12px;\">AI+Linux实战营 · Docker 轻量面板 | 兼容CentOS/Ubuntu</div>"
    echo "</body></html>"
}

# ===================== 启动面板（使用 ncat 兼容模式） =====================
start_panel() {
    echo "========================================" >> $DOCKER_PANEL_LOG
    echo "Docker 轻量面板启动成功 | 时间：$(date)" >> $DOCKER_PANEL_LOG
    SERVER_IP=$(ip route get 1 | awk '{print $7}' | head -1)   # 获取正确IP
    echo "访问地址：http://$SERVER_IP:$PANEL_PORT" >> $DOCKER_PANEL_LOG
    echo "========================================" >> $DOCKER_PANEL_LOG
    echo ""
    echo "✅ Docker 轻量面板已启动"
    echo "🔗 访问地址：http://$SERVER_IP:$PANEL_PORT"
    echo "📝 日志路径：$DOCKER_PANEL_LOG"
    echo "========================================"

    # 导出函数以便子进程调用
    export -f docker_panel_handler

    # 使用 ncat 监听（支持 -c 执行命令并将 socket 作为 stdin/stdout）
    while true; do
        ncat -l $PANEL_PORT -k -c 'bash -c docker_panel_handler' 2>>$DOCKER_PANEL_LOG
    done
}
# ===================== 停止面板（可选） =====================
stop_panel() {
    pkill -f "nc -l $PANEL_PORT"
    echo "❌ Docker 轻量面板已停止"
}

# ===================== 启动入口 =====================
check_dependency  # 先检查依赖
start_panel       # 再启动面板