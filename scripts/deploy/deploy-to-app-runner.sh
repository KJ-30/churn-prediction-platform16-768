#!/bin/bash
set -e

echo "=== AWS App Runner 部署脚本 ==="

# 检查必要的环境变量
required_vars=("AWS_REGION" "ECR_REPOSITORY_URI" "IMAGE_TAG")
for var in "${required_vars[@]}"; do
    if [ -z "${!var}" ]; then
        echo "错误: 环境变量 $var 未设置"
        exit 1
    fi
done

echo "使用以下配置进行部署:"
echo "AWS 区域: $AWS_REGION"
echo "ECR 仓库: $ECR_REPOSITORY_URI"
echo "镜像标签: $IMAGE_TAG"

# 验证镜像是否存在
echo "验证镜像是否存在..."
if docker inspect "$ECR_REPOSITORY_URI:$IMAGE_TAG" &> /dev/null || \
    docker inspect "$ECR_REPOSITORY_URI:latest" &> /dev/null; then
    echo "镜像验证成功"
else
    echo "警告: 本地未找到镜像，尝试从ECR拉取..."
    aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$ECR_REPOSITORY_URI"
    docker pull "$ECR_REPOSITORY_URI:$IMAGE_TAG"
fi

# 获取应用名称
APP_NAME="fastapi-ecommerce-backend"
SERVICE_NAME="fastapi-service"

echo "检查 App Runner 服务是否存在..."
if aws apprunner list-services --region "$AWS_REGION" --query "ServiceSummaryList[?ServiceName=='$SERVICE_NAME'].ServiceName" --output text | grep -q "$SERVICE_NAME"; then
    echo "服务已存在，更新服务..."
    aws apprunner update-service \
        --region "$AWS_REGION" \
        --service-arn "$(aws apprunner list-services --region "$AWS_REGION" --query "ServiceSummaryList[?ServiceName=='$SERVICE_NAME'].ServiceArn" --output text)" \
        --source-configuration "ImageRepository={ImageRepositoryType=ECR,ImageIdentifier=$ECR_REPOSITORY_URI:$IMAGE_TAG,AutoDeploymentsEnabled=true}"
else
    echo "服务不存在，创建新服务..."
    aws apprunner create-service \
        --region "$AWS_REGION" \
        --service-name "$SERVICE_NAME" \
        --source-configuration "ImageRepository={ImageRepositoryType=ECR,ImageIdentifier=$ECR_REPOSITORY_URI:$IMAGE_TAG,AutoDeploymentsEnabled=true}" \
        --instance-configuration "Cpu=1024,Memory=2048" \
        --auto-scaling-configuration-arn "arn:aws:apprunner:$AWS_REGION::autoscalingconfiguration/default/DefaultConfiguration/1"
fi

echo "=== 部署完成 ==="