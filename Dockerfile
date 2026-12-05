# YYC³ 0379-world Dockerfile
# 多阶段构建，优化镜像大小和构建速度

# ============================================
# 阶段 1: 基础镜像
# ============================================
FROM python:3.11-slim AS base

# 元数据
LABEL maintainer="YanYuCloudCube Team <admin@0379.email>"
LABEL version="1.0.0"
LABEL description="YYC³ 0379-world API Service"
LABEL project="yyc3-api-world"

# 设置环境变量
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONPATH=/app

# 安装系统依赖
# APT_MIRROR 可构建时注入（2026-10-06：NAS 直连 deb.debian.org 卡死致全量重建挂起，
# 默认切清华 debian 源；恢复官方源传 --build-arg APT_MIRROR=）
ARG APT_MIRROR=mirrors.tuna.tsinghua.edu.cn
RUN if [ -n "$APT_MIRROR" ]; then \
        sed -i "s|deb.debian.org|$APT_MIRROR|g; s|security.debian.org|$APT_MIRROR|g" \
            /etc/apt/sources.list.d/debian.sources 2>/dev/null || \
        sed -i "s|deb.debian.org|$APT_MIRROR|g; s|security.debian.org|$APT_MIRROR|g" \
            /etc/apt/sources.list; \
    fi \
    && apt-get update && apt-get install -y --no-install-recommends \
    gcc \
    g++ \
    libpq-dev \
    && rm -rf /var/lib/apt/lists/*

# 设置工作目录
WORKDIR /app

# ============================================
# 阶段 2: 构建阶段
# ============================================
FROM base AS builder

# 复制依赖文件
COPY requirements.txt requirements.lock ./

# 安装 Python 依赖
# P2 依赖治理（2026-10-11 审计修复）：生产构建改用 requirements.lock（全 pin 可复现），
# 消除 requirements.txt 宽松 pin 的漂移面；lock 按 python:3.11 目标解析
#（uv pip compile --python-version 3.11，已实测完整安装通过）。
# PIP_INDEX_URL 可在构建时注入（NAS/ECS 国内环境走清华源）
ARG PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
RUN pip install --user -i $PIP_INDEX_URL -r requirements.lock

# ============================================
# 阶段 3: 生产镜像
# ============================================
FROM base AS production

# 从构建阶段复制依赖
# 2026-10-06 修复：builder 以 pip --user 安装落在 /root/.local，USER appuser 后无权读
# root 家目录（Permission denied 崩溃环）——拷贝至 appuser 家目录并改属主（uid 1000）
COPY --from=builder --chown=1000:1000 /root/.local /home/appuser/.local

# 更新 PATH
ENV PATH=/home/appuser/.local/bin:$PATH

# 创建非 root 用户（先建用户，COPY --chown 引用 uid）
# 2026-12-05 修复：RUN chown -R /app 自 11-17 起全部失败（TOS 构建器 chown(2) 受限，
# 判例 COMPOSE_FAIL f3c1b520/11d281a8 三连）——改 COPY --chown 由 daemon 解包期定属主，
# 绕开构建容器内 chown 系统调用；行为等价（app+agents 属 uid 1000）
RUN useradd -m -u 1000 appuser

# 2026-12-05 修复②：/app 不再整体 chown → appuser 无法在 CWD(/app) 建 logs/（崩溃环）
# 日志目录改指 appuser 家目录（useradd -m 天然可写）；logger 侧 LOG_DIR 环境变量支持
ENV LOG_DIR=/home/appuser/logs

# 复制应用代码（core/api 映射为 app 包，与生产运行布局一致；--chown 同步定属主）
COPY --chown=1000:1000 core/api/ /app/app/
# AI Family Agent 独立包（PYTHONPATH=/app 使 core.agents 可导入；Phase 1 适配点 A1/A2）
COPY --chown=1000:1000 core/agents/ /app/core/agents/

# 切换到非 root 用户
USER appuser

# 暴露端口
EXPOSE 8000

# 健康检查
HEALTHCHECK --interval=30s --timeout=10s --start-period=40s --retries=3 \
    CMD python -c "import requests; requests.get('http://localhost:8000/v1/ping')" || exit 1

# 启动命令（uvicorn 多 worker + 优雅关闭，与生产容器一致）
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "4", "--log-level", "info"]

# ============================================
# 阶段 4: 开发镜像
# ============================================
FROM base AS development

# 安装开发依赖
COPY requirements.txt .
RUN pip install -i ${PIP_INDEX_URL:-https://pypi.tuna.tsinghua.edu.cn/simple} -r requirements.txt

# 安装开发工具（2026-10-06：补清华源——裸连 pypi 18kB/s 致 NAS 全量重建卡死 20min+）
RUN pip install -i ${PIP_INDEX_URL:-https://pypi.tuna.tsinghua.edu.cn/simple} \
    pytest \
    pytest-cov \
    black \
    flake8 \
    mypy \
    ipython

# 复制应用代码（core/api 映射为 app 包，与生产布局一致）
COPY core/api/ /app/app/
COPY core/agents/ /app/core/agents/

# 暴露端口
EXPOSE 8000

# 开发模式启动命令（uvicorn --reload 热重载）
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--reload"]

# ============================================
# 构建说明
# ============================================
#
# 构建生产镜像:
#   docker build -t yyc3-api-world:latest --target production .
#
# 构建开发镜像:
#   docker build -t yyc3-api-world:dev --target development .
#
# 运行容器:
#   docker run -d -p 8000:8000 --env-file .env yyc3-api-world:latest
#
# 使用 Docker Compose:
#   docker-compose up -d
#
# ============================================
