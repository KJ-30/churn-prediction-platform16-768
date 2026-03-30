#!/bin/bash
set -euo pipefail

APP_NAME="churn-platform-api"
SERVICE_NAME="${APP_NAME}-service"

SHORT_SHA=$(echo "${GITHUB_SHA}" | cut -c1-7)
BRANCH_NAME=$(echo "${GITHUB_REF_NAME}" | sed 's/\//-/g')
IMAGE_TAG="${BRANCH_NAME}-${SHORT_SHA}"

ECR_IMAGE="${ECR_REPOSITORY_URI}:${IMAGE_TAG}"

echo "=========================================="
echo "Deploying to AWS App Runner"
echo "=========================================="
echo "App Name: ${APP_NAME}"
echo "Service Name: ${SERVICE_NAME}"
echo "ECR Image: ${ECR_IMAGE}"
echo "Region: ${AWS_REGION}"
echo "=========================================="

EXISTING_SERVICE=$(aws apprunner list-services --region "${AWS_REGION}" --query "ServiceSummaryList[?ServiceName=='${SERVICE_NAME}'].ServiceName" --output text 2>/dev/null || echo "")

if [ "${EXISTING_SERVICE}" == "${SERVICE_NAME}" ]; then
    echo "Updating existing App Runner service: ${SERVICE_NAME}"
    
    aws apprunner update-service \
        --region "${AWS_REGION}" \
        --service-arn "$(aws apprunner describe-service --service-name "${SERVICE_NAME}" --region "${AWS_REGION}" --query 'Service.ServiceArn' --output text)" \
        --source-configuration "ImageRepository={ImageIdentifier=${ECR_IMAGE},ImageRepositoryType=ECR,ImageConfiguration={Port=80}}" \
        --query 'Service.Status' --output text
    
    echo "Service update initiated. Waiting for deployment to complete..."
    
    aws apprunner wait service-updated \
        --region "${AWS_REGION}" \
        --service-arn "$(aws apprunner describe-service --service-name "${SERVICE_NAME}" --region "${AWS_REGION}" --query 'Service.ServiceArn' --output text)"
    
else
    echo "Creating new App Runner service: ${SERVICE_NAME}"
    
    IAM_ROLE_NAME="${APP_NAME}-instance-role"
    ECR_ACCESS_ROLE_NAME="${APP_NAME}-ecr-access-role"
    
    INSTANCE_ROLE_ARN=$(aws iam get-role --role-name "${IAM_ROLE_NAME}" --query 'Role.Arn' --output text 2>/dev/null || echo "")
    
    if [ -z "${INSTANCE_ROLE_ARN}" ] || [ "${INSTANCE_ROLE_ARN}" == "None" ]; then
        echo "Creating IAM role for App Runner instance: ${IAM_ROLE_NAME}"
        
        TRUST_POLICY='{
            "Version": "2012-10-17",
            "Statement": [{
                "Effect": "Allow",
                "Principal": {"Service": "tasks.apprunner.amazonaws.com"},
                "Action": "sts:AssumeRole"
            }]
        }'
        
        aws iam create-role \
            --role-name "${IAM_ROLE_NAME}" \
            --assume-role-policy-document "${TRUST_POLICY}" \
            --description "App Runner instance role for ${APP_NAME}" || true
        
        aws iam attach-role-policy \
            --role-name "${IAM_ROLE_NAME}" \
            --policy-arn "arn:aws:iam::aws:policy/service-role/AWSAppRunnerServicePolicyForECRAccess" || true
        
        INSTANCE_ROLE_ARN=$(aws iam get-role --role-name "${IAM_ROLE_NAME}" --query 'Role.Arn' --output text)
        
        echo "Waiting for IAM role propagation..."
        sleep 10
    fi
    
    ECR_ACCESS_ROLE_ARN=$(aws iam get-role --role-name "${ECR_ACCESS_ROLE_NAME}" --query 'Role.Arn' --output text 2>/dev/null || echo "")
    
    if [ -z "${ECR_ACCESS_ROLE_ARN}" ] || [ "${ECR_ACCESS_ROLE_ARN}" == "None" ]; then
        echo "Creating ECR access role: ${ECR_ACCESS_ROLE_NAME}"
        
        ECR_TRUST_POLICY='{
            "Version": "2012-10-17",
            "Statement": [{
                "Effect": "Allow",
                "Principal": {"Service": "build.apprunner.amazonaws.com"},
                "Action": "sts:AssumeRole"
            }]
        }'
        
        aws iam create-role \
            --role-name "${ECR_ACCESS_ROLE_NAME}" \
            --assume-role-policy-document "${ECR_TRUST_POLICY}" \
            --description "App Runner ECR access role for ${APP_NAME}" || true
        
        aws iam attach-role-policy \
            --role-name "${ECR_ACCESS_ROLE_NAME}" \
            --policy-arn "arn:aws:iam::aws:policy/service-role/AWSAppRunnerServicePolicyForECRAccess" || true
        
        ECR_ACCESS_ROLE_ARN=$(aws iam get-role --role-name "${ECR_ACCESS_ROLE_NAME}" --query 'Role.Arn' --output text)
        
        echo "Waiting for IAM role propagation..."
        sleep 10
    fi
    
    aws apprunner create-service \
        --region "${AWS_REGION}" \
        --service-name "${SERVICE_NAME}" \
        --source-configuration "ImageRepository={ImageIdentifier=${ECR_IMAGE},ImageRepositoryType=ECR,ImageConfiguration={Port=80,RuntimeEnvironmentVariables={}},AutoDeploymentsEnabled=true,AuthenticationConfiguration={AccessRoleArn=${ECR_ACCESS_ROLE_ARN}}}" \
        --instance-configuration "Cpu=1,Memory=2,InstanceRoleArn=${INSTANCE_ROLE_ARN}" \
        --auto-scaling-configuration-arn "arn:aws:apprunner:${AWS_REGION}:$(aws sts get-caller-identity --query Account --output text):autoscalingconfiguration/default/1" \
        --health-check-configuration "Protocol=HTTP,Path=/docs,Interval=30,Timeout=10,HealthyThreshold=3,UnhealthyThreshold=5" \
        --query 'Service.ServiceArn' --output text
    
    echo "Service creation initiated. Waiting for service to be ready..."
    
    aws apprunner wait service-created \
        --region "${AWS_REGION}" \
        --service-arn "$(aws apprunner describe-service --service-name "${SERVICE_NAME}" --region "${AWS_REGION}" --query 'Service.ServiceArn' --output text)"
fi

SERVICE_URL=$(aws apprunner describe-service \
    --service-name "${SERVICE_NAME}" \
    --region "${AWS_REGION}" \
    --query 'Service.ServiceUrl' --output text)

echo "=========================================="
echo "Deployment completed successfully!"
echo "Service URL: https://${SERVICE_URL}"
echo "Health Check: https://${SERVICE_URL}/docs"
echo "=========================================="

echo "SERVICE_URL=https://${SERVICE_URL}" >> $GITHUB_ENV
