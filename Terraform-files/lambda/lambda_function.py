import os

import boto3

ecs = boto3.client("ecs", region_name=os.environ.get("AWS_REGION", "us-east-1"))

CLUSTER = os.environ["CLUSTER"]
SERVICE = os.environ["SERVICE"]


def lambda_handler(event, context):
    print("Received ECR image push event:")
    print(event)

    ecs.update_service(
        cluster=CLUSTER,
        service=SERVICE,
        forceNewDeployment=True,
    )

    print("ECS deployment triggered successfully")
    return {
        "statusCode": 200,
        "body": "ECS deployment triggered successfully",
    }
