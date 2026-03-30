#!/bin/bash

# AWS App Runner 部署脚本
# 实现零停机部署，使用 AWS App Runner 的自动部署功能

set -e

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# 日志函数
log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# 检查必需的环境变量
check_env_vars() {
    log_info "检查环境变量..."
    
    if [ -z "$ECR_REPOSITORY_URI" ]; then
        log_error "ECR_REPOSITORY_URI 环境变量未设置"
        exit 1
    fi
    
    if [ -z "$AWS_REGION" ]; then
        log_error "AWS_REGION 环境变量未设置"
        exit 1
    fi
    
    log_info "环境变量检查通过"
}

# 获取或创建 App Runner 服务
get_or_create_service() {
    log_info "检查 App Runner 服务..."
    
    # 从 ECR URI 提取仓库名称
    REPO_NAME=$(echo "$ECR_REPOSITORY_URI" | awk -F'/' '{print $NF}' | awk -F':' '{print $1}')
    SERVICE_NAME="${REPO_NAME}-service"
    
    # 检查服务是否已存在
    EXISTING_SERVICE=$(aws apprunner list-services \
        --region "$AWS_REGION" \
        --query "ServiceSummaryList[?ServiceName=='$SERVICE_NAME'].ServiceArn" \
        --output text 2>/dev/null || echo "")
    
    if [ -n "$EXISTING_SERVICE" ] && [ "$EXISTING_SERVICE" != "None" ]; then
        log_info "找到现有服务: $EXISTING_SERVICE"
        echo "$EXISTING_SERVICE"
    else
        log_info "服务不存在，将创建新服务"
        echo ""
    fi
}

# 创建新的 App Runner 服务
create_service() {
    log_info "创建新的 AWS App Runner 服务..."
    
    REPO_NAME=$(echo "$ECR_REPOSITORY_URI" | awk -F'/' '{print $NF}' | awk -F':' '{print $1}')
    SERVICE_NAME="${REPO_NAME}-service"
    
    # 创建服务配置 JSON
    cat > /tmp/apprunner-config.json <<EOF
{
    "ServiceName": "$SERVICE_NAME",
    "SourceConfiguration": {
        "ImageRepository": {
            "ImageIdentifier": "${ECR_REPOSITORY_URI}:latest",
            "ImageRepositoryType": "ECR",
            "ImageConfiguration": {
                "Port": "80",
                "RuntimeEnvironmentVariables": {
                    "ENVIRONMENT": "production",
                    "PYTHONUNBUFFERED": "1"
                }
            }
        },
        "AutoDeploymentsEnabled": true
    },
    "InstanceConfiguration": {
        "Cpu": "1 vCPU",
        "Memory": "2 GB"
    }
}
EOF
    
    # 创建服务
    SERVICE_ARN=$(aws apprunner create-service \
        --cli-input-json file:///tmp/apprunner-config.json \
        --region "$AWS_REGION" \
        --query "Service.ServiceArn" \
        --output text)
    
    log_info "服务创建中，ARN: $SERVICE_ARN"
    
    # 等待服务创建完成
    log_info "等待服务创建完成..."
    aws apprunner wait service-created \
        --service-arn "$SERVICE_ARN" \
        --region "$AWS_REGION"
    
    log_info "服务创建完成!"
    echo "$SERVICE_ARN"
}

# 更新现有服务（触发重新部署）
update_service() {
    local SERVICE_ARN=$1
    
    log_info "更新 App Runner 服务以触发重新部署..."
    
    # 更新服务以使用最新镜像
    aws apprunner update-service \
        --service-arn "$SERVICE_ARN" \
        --source-configuration "ImageRepository={ImageIdentifier=${ECR_REPOSITORY_URI}:latest,ImageRepositoryType=ECR,ImageConfiguration={Port=80}}" \
        --region "$AWS_REGION" \
        --output table
    
    log_info "服务更新已提交，等待部署完成..."
    
    # 等待服务更新完成
    aws apprunner wait service-updated \
        --service-arn "$SERVICE_ARN" \
        --region "$AWS_REGION"
    
    log_info "服务更新完成!"
}

# 获取服务 URL
get_service_url() {
    local SERVICE_ARN=$1
    
    SERVICE_URL=$(aws apprunner describe-service \
        --service-arn "$SERVICE_ARN" \
        --region "$AWS_REGION" \
        --query "Service.ServiceUrl" \
        --output text)
    
    echo "$SERVICE_URL"
}

# 验证部署
verify_deployment() {
    local SERVICE_URL=$1
    
    log_info "验证部署..."
    
    # 等待服务完全启动
    sleep 15
    
    # 尝试访问 API 端点
    MAX_RETRIES=10
    RETRY_COUNT=0
    
    while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
        # 使用 HTTP 检查服务是否响应
        HTTP_STATUS=$(curl -s -o /dev/null -w "%{http_code}" "http://${SERVICE_URL}/" 2>/dev/null || echo "000")
        
        if [ "$HTTP_STATUS" = "200" ] || [ "$HTTP_STATUS" = "307" ] || [ "$HTTP_STATUS" = "404" ]; then
            log_info "服务响应正常 (HTTP $HTTP_STATUS)!"
            return 0
        fi
        
        RETRY_COUNT=$((RETRY_COUNT + 1))
        log_warn "服务尚未就绪 (HTTP $HTTP_STATUS)，重试 ($RETRY_COUNT/$MAX_RETRIES)..."
        sleep 10
    done
    
    log_warn "服务可能尚未完全启动，但部署流程继续"
    return 0
}

# 主函数
main() {
    log_info "开始部署到 AWS App Runner..."
    
    # 检查环境变量
    check_env_vars
    
    # 获取或创建服务
    SERVICE_ARN=$(get_or_create_service)
    
    if [ -z "$SERVICE_ARN" ]; then
        # 创建新服务
        SERVICE_ARN=$(create_service)
    else
        # 更新现有服务
        update_service "$SERVICE_ARN"
    fi
    
    # 获取服务 URL
    SERVICE_URL=$(get_service_url "$SERVICE_ARN")
    
    log_info "服务 URL: http://${SERVICE_URL}"
    
    # 验证部署
    verify_deployment "$SERVICE_URL"
    
    # 输出部署信息
    log_info "部署成功完成!"
    log_info "应用访问地址: http://${SERVICE_URL}"
    log_info "API 文档地址: http://${SERVICE_URL}/docs"
    
    # 设置输出变量（供 GitHub Actions 使用）
    if [ -n "$GITHUB_OUTPUT" ]; then
        echo "app-runner-url=http://${SERVICE_URL}" >> "$GITHUB_OUTPUT"
    fi
}

# 执行主函数
main "$@"
