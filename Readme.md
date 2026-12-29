# FastAPI on AWS: Deployment Guide

In this project I deployed a FastAPI backend on AWS using ECS Fargate, an Application Load Balancer and CloudFront for HTTPS. I also set up autoscaling and continuous deployment, so pushing a new image to ECR automatically rolls out a new version. First I did everything by hand in the console (Part 1), then I rewrote the whole setup in Terraform (Part 2).

Terraform Portion of this project: [Terraform-Fastapi-backend-AWS](https://github.com/Dpk808/Terraform-Fastapi-backend-AWS)

## Architecture

![Architecture diagram](https://github.com/Dpk808/FastAPI-backend-AWS/blob/main/Screenshots/1%20fastapi-aws-architecture.png)

## Final values

These are the values I ended up with after setting everything up.

| Item | Value |
|---|---|
| ECR repo | `fastapi-backend` |
| Cluster | `fastapi-cluster-three` (Container Insights on) |
| Task definition | `fastapi-re2` |
| Container | `fastapi-container-re2`, ports 80 and 8000 (only 8000 is used) |
| Task size | Fargate, Linux/X86_64, 2048 CPU (2 vCPU), 4096 MB |
| Service | `fastapi-re2-service-sec3`, capacity provider `FARGATE` |
| Deployment | Rolling, min healthy 100%, max 200%, circuit breaker + rollback |
| Autoscaling | Target tracking, `ECSServiceAverageCPUUtilization` = 70, out 60s, in 180s, min 1, max 6 |
| ALB / Target group | `fastapi-lb` (internet-facing, IPv4) / `fastapi-tg` (IP, HTTP, 8000) |
| Health check | `/`, traffic port, expects HTTP 200 |
| Secret | `fastapi/supabase/database-url`, JSON `{"DATABASE_URL": "..."}`, rotation off |
| Lambda | `ecr-ecs-auto-deploy`, Python 3.15 |
| EventBridge rule | `ecr-image-push-to-ecs` |

---

## Part 1: Manual steps (console)

### 1. Registry
1. I created the ECR repo `fastapi-backend`.
2. I built the image for `linux/amd64` and pushed it:
   ```bash
   aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin <account>.dkr.ecr.us-east-1.amazonaws.com
   docker build --platform linux/amd64 -t fastapi-backend .
   docker tag fastapi-backend:latest <account>.dkr.ecr.us-east-1.amazonaws.com/fastapi-backend:latest
   docker push <account>.dkr.ecr.us-east-1.amazonaws.com/fastapi-backend:latest
   ```

### 2. Secret and IAM
1. In Secrets Manager I created `fastapi/supabase/database-url` as a key/value (JSON) secret with the key `DATABASE_URL`, and left rotation off.
2. I created the task execution role and attached the `AmazonECSTaskExecutionRolePolicy` managed policy.
3. I added an inline policy called `FastAPISecretsManagerAccess`:
   ```json
   {
     "Version": "2012-10-17",
     "Statement": [{
       "Effect": "Allow",
       "Action": "secretsmanager:GetSecretValue",
       "Resource": "arn:aws:secretsmanager:us-east-1:<account>:secret:fastapi/supabase/database-url-XXXXXX"
     }]
   }
   ```
   The policy uses the plain secret ARN. The `:DATABASE_URL::` suffix is only used in the task definition.

### 3. Security groups (blocking public access)
| Group | Inbound rule |
|---|---|
| ALB SG | TCP 80 **from the CloudFront managed prefix list** `com.amazonaws.global.cloudfront.origin-facing` (not `0.0.0.0/0`) |
| ECS SG | TCP 8000 **from the ALB SG only** |

Nothing else is open. I didn't open port 443 on the ALB because CloudFront talks to the ALB over HTTP.

### 4. Load balancer
1. I created the target group `fastapi-tg`: type IP, HTTP, port 8000, health check on `/` expecting 200.
2. I created the ALB `fastapi-lb`: internet-facing, IPv4, default VPC, subnets in us-east-1e and us-east-1f, using the ALB SG.
3. I added a listener on HTTP:80 that forwards to `fastapi-tg`.

### 5. ECS
1. I created the cluster `fastapi-cluster-three` with Container Insights on.
2. I created the task definition `fastapi-re2`:
   - Fargate, Linux/X86_64, 2 vCPU / 4 GB.
   - Execution role and task role are both the role from step 2.
   - Container `fastapi-container-re2`, image `<ECR URL>:latest`, ports 80 and 8000.
   - Secret env var `DATABASE_URL` with valueFrom `<secret ARN>:DATABASE_URL::`.
   - Logs: `awslogs`, group `/ecs/fastapi-re2`, prefix `ecs`.
3. I created the service `fastapi-re2-service-sec3`:
   - Capacity provider `FARGATE`, desired count 1.
   - The same two subnets, the ECS SG, and public IP **enabled**. This is needed to pull from ECR in public subnets, and the SG still blocks inbound traffic.
   - Load balancer: `fastapi-container-re2:8000` → `fastapi-tg`.
   - Rolling deployment with circuit breaker and rollback.
4. I enabled autoscaling: min 1, max 6, target tracking, policy `fastapi-cpu-scaling`, CPU 70, scale-out cooldown 60, scale-in cooldown 180.

### 6. HTTPS with CloudFront
1. I created a distribution with the ALB DNS name as the origin: protocol **HTTP only**, port 80, no Origin Shield.
2. Default behavior (`*`):
   - Viewer protocol: redirect HTTP to HTTPS.
   - Allowed methods: GET, HEAD, OPTIONS, PUT, POST, PATCH, DELETE.
   - Cache policy: `CachingDisabled`.
   - Origin request policy: `AllViewer`.
3. I set the Amplify API base URL to `https://<id>.cloudfront.net` and redeployed the frontend.

### 7. Continuous deployment
1. I created the role `ECR-ECS-AutoDeploy-Lambda-Role` (trusted entity: Lambda) with `AWSLambdaBasicExecutionRole` and an inline policy `ECSForceDeploymentPermission` that allows `ecs:UpdateService` on the service ARN.
2. I created the Lambda `ecr-ecs-auto-deploy` (Python 3.15, using that role):
   ```python
   import boto3

   ecs = boto3.client("ecs", region_name="us-east-1")
   CLUSTER = "fastapi-cluster-three"
   SERVICE = "fastapi-re2-service-sec3"

   def lambda_handler(event, context):
       print("Received ECR image push event:")
       print(event)
       ecs.update_service(cluster=CLUSTER, service=SERVICE, forceNewDeployment=True)
       print("ECS deployment triggered successfully")
       return {"statusCode": 200, "body": "ECS deployment triggered successfully"}
   ```
3. In EventBridge I created the rule `ecr-image-push-to-ecs` on the default bus with this pattern, and set the Lambda as the target:
   ```json
   {
     "source": ["aws.ecr"],
     "detail-type": ["ECR Image Action"],
     "detail": {
       "action-type": ["PUSH"],
       "result": ["SUCCESS"],
       "repository-name": ["fastapi-backend"]
     }
   }
   ```
4. To test it, I pushed a new image. A new task started and the old one drained on its own.

---

## Part 2: Terraform (automated)

After getting everything working in the console, I wrote a Terraform version of the same setup. It lives in `fastapi-aws-terraform.zip` and covers everything in Part 1:

| File | Contents |
|---|---|
| `versions.tf`, `variables.tf` | Providers and all settings (defaults match the table above) |
| `ecr.tf` | ECR repo |
| `secrets.tf`, `iam.tf` | Secret, execution role, Lambda role, inline policies |
| `network.tf` | Default VPC lookup, locked-down security groups |
| `alb.tf` | ALB, target group, listener |
| `ecs.tf` | Cluster, logs, task definition, service, autoscaling |
| `cloudfront.tf` | HTTPS distribution |
| `cicd.tf`, `lambda/lambda_function.py` | Lambda, EventBridge rule and permission |
| `outputs.tf` | ECR URL, ALB DNS, **API URL for Amplify**, push commands |

### Before you start
- Install Terraform ≥ 1.5 and configure AWS credentials (`aws configure`).
- **The manual setup from Part 1 uses the same resource names** (cluster, service, ALB, target group, secret, IAM roles, Lambda, rule), and Terraform can't create duplicates. Either delete the manually created resources first, or change the name variables in `variables.tf`. The ECR repo and secret names clash too.
- `lambda_runtime` defaults to Python 3.15. If AWS rejects it in your region, set `lambda_runtime = "python3.13"`.

### Run it
```bash
unzip fastapi-aws-terraform.zip && cd tf
export TF_VAR_database_url='postgresql://user:password@host:5432/dbname'

terraform init

# 1) Create only the registry, then push an image
terraform apply -target=aws_ecr_repository.app
#    run the commands from: terraform output docker_push_commands

# 2) Create everything else
terraform apply

# 3) Copy the HTTPS URL into Amplify
terraform output api_url
```

### Parking the service to save money
Setting the desired count to 0 isn't enough, because autoscaling with min 1 just scales it back up. To park the service I use:
```bash
terraform apply -var desired_count=0 -var min_capacity=0
```
`desired_count` is only applied when the service is created. After that Terraform ignores it so autoscaling doesn't fight my applies. To change the live count I set it with the AWS CLI:
```bash
aws ecs update-service --cluster fastapi-cluster-three --service fastapi-re2-service-sec3 --desired-count 1
```
With min capacity at 0 the autoscaler won't undo it. The ALB (~$16–20/month) keeps billing while parked. `terraform destroy` removes everything.

---

## Notes and caveats

- **Security:** the ALB only accepts traffic from CloudFront, and the tasks only accept traffic from the ALB. The CloudFront prefix list counts as about 55 rules against the security group's default limit of 60, which is fine for this setup.
- **CloudFront → ALB is HTTP**, so that hop is unencrypted inside AWS. This is the setup I had working. Adding an ACM certificate and a custom domain would allow HTTPS end to end.
- **The secret value ends up in the Terraform state file.** Keep state private, and use a remote encrypted backend (S3) if the project is shared. Never commit `terraform.tfvars` or `*.tfstate`.
- **Health check:** the app must return HTTP 200 on `/`, otherwise tasks are marked unhealthy and replaced repeatedly.
- **Unused port 80:** I mapped it in the container to match my original setup, but it isn't wired to anything. It can be removed from `ecs.tf`.
- **Terraform is untested:** I haven't run `terraform validate` on this yet, so run `terraform init && terraform validate && terraform plan` and check the plan before applying.

---

# Follow along steps

These are the screenshots from my original console walkthrough.

### 1a Created an ECR
![Created an ECR](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/1a%20Created%20an%20ECR.png)

### 1b Build image and push to ECR
![Build image and push to ECR](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/1b%20Build%20Image%20and%20push%20to%20ECR.png)

### 1c Image is pushed to AWS
![Image is pushed to AWS](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/1c%20Image%20is%20puched%20to%20AWS.png)

### 2a Created a new cluster
![Created a new cluster](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/2a%20Create%20a%20new%20cluster.png)

### 2b Created a task definition
![Created a task definition](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/2b%20Create%20a%20task%20definition.png)

### 2b.2 Task definition, part 2
![Task definition part 2](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/2b.2%20task%20definition%20part%202.png)

### 2c Added ports and environment variable value
![Added ports and environment variable value](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/2c%20Add%20ports%20and%20environment%20variable%20value.png)

### 2d Ran the task after creating the task definition
![Run task after creating the task definition](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/2d%20Run%20task%20after%20creating%20the%20task%20definition.png)

### 3a Chose the cluster while running the task
![Choose the cluster while running the task](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/3a%20Choose%20the%20cluster%20while%20running%20the%20task.png)

### 3b Selected the VPC and the 2 public subnets I created earlier
![Select the VPC and the 2 public subnets](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/3b%20select%20the%20VPC%20and%20the%202%20public%20subnets%20previously%20created.png)

### 3c The app is running
![The app is running](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/3c%20The%20app%20is%20running.png)

### 3d Checking the database connection
![Checking database connection](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/3d%20Checking%20database%20connection.png)

### 3e Database is connected
![Database is connected](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/3e%20Databse%20is%20conencted.png)

### 4a Created the frontend with AWS Amplify
![Creating frontend via AWS Amplify](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/4a%20Creating%20Frontend%20via%20AWS%20Amplify.png)

### 4b Authorized Amplify for repo access
![Authorizing Amplify for repo access](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/4b%20Authorizing%20amplify%20for%20repo%20access.png)

### 4c App is deployed, but there's an HTTP/HTTPS issue
![App is deployed but http and https issue](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/4c%20App%20is%20deployed%20but%20http%20and%20https%20issue.png)

### 5a Created a load balancer
![Create a load balancer](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/5a%20create%20a%20load%20balancer.png)

### 5b Created a target group
![Create a target group](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/5b%20create%20a%20target%20group.png)

### 6a Created a CloudFront distribution
![Create a CloudFront distribution](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/6a%20create%20a%20cloudfront%20distribution.png)

### 6b Selected the ALB as the CloudFront origin
![Selecting the ALB for CloudFront](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/6b%20Selecting%20the%20ALB%20for%20cloudfront.png)

### 6c CloudFront behavior settings
![CloudFront behavior settings](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/6c%20Cloudfront%20behaviour%20settings.png)

### 6d CloudFront origin settings
![CloudFront origin settings](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/6d%20Cloudfront%20origin%20settings.png)

### 6e CloudFront works
![CloudFront works](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/6e%20Cloudfront%20works.png)

### 7a Deploying the app on Amplify
![Deploying app on Amplify](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/7a%20Deploying%20app%20on%20amazon%20amplify.png)

### 7b Amplify app created
![Amplify app created](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/7b%20Amplify%20app%20created.png)

### 7c The app works
![The app works](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/7c%20The%20app%20works%20perfectly.png)

### 8a Enabled autoscaling on the ECS service
![Enabling autoscaling on the ECS service](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/8a%20Enabling%20Autoscaling%20on%20the%20ECS%20service.png)

### 8b Added the scaling policy
![Adding scaling policy](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/8b%20Adding%20scaling%20policy.png)

### 8c Autoscaling is enabled
![Autoscaling is enabled](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/8c%20Auto%20scaling%20is%20enabled.png)

### 9a Monitoring was already enabled
![Monitoring was already enabled](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/9a%20Monitoring%20was%20already%20enabled.png)

### 9b Opened CloudWatch metrics from the tasks
![Open CloudWatch metrics from tasks](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/9b%20Open%20Cloudwatch%20metrics%20from%20tasks.png)

### 9c CloudWatch dashboard showing resource usage
![CloudWatch dashboard showing the resource usage](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/9c%20Cloudwatch%20dashboard%20showing%20the%20resource%20usage.png)

### 10a Hardened the ECS security group
![Hardening the SG of ECS](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10a%20Hardening%20the%20sg%20of%20ECS.png)

### 10b Load balancer's security group looks good
![Load balancer's security group is good](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10b%20Load%20balancer%27s%20security%20group%20is%20good.png)

### 10c Created a secret for the env variable
![Create a secret for the env](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10c%20Create%20a%20secrets%20for%20the%20env.png)

### 10d Secret has been created
![Secret has been created](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10d%20secrets%20has%20been%20created.png)

### 10e Opened the ECS task execution role
![Open the ECS task execution role](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10e%20Open%20the%20ECS%20task%20execution%20role.png)

### 10f Attached a new policy to the ecsTaskExecutionRole
![Attach a new policy to the ecsTaskExecutionRole](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10f%20Attach%20a%20new%20policy%20to%20the%20ecstaskexecutionrole.png)

### 10g Added the secret's ARN to the policy
![Add the secret's ARN in the policy](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10g%20Add%20the%20secret%27s%20ARN%20in%20the%20policy.png)

### 10h Named the new policy
![Named the new policy](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/10h%20Named%20the%20new%20policy.png)

### 11a Created a new task definition revision for the secret
![Create a new revision for the secrets](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/11a%20Create%20a%20new%20revision%20for%20the%20secrets.png)

### 11b Added the secret's value in the environment field
![Add the secret's value in the environment field](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/11b%20Add%20the%20secrets%20value%20in%20the%20environment%20field.png)

### 11c Updated the ECS service to use the latest revision
![Update the service to use the latest revision](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/11c%20Finally%20update%20the%20services%20tab%20in%20the%20ECS%20to%20use%20the%20lates%20revision.png)

### 12a Stopped the tasks
![I stopped the tasks](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/12a%20I%20stopped%20the%20tasks.png)

### 12b ECS service is starting 1 task automatically
![ECS service is auto starting 1 task](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/12b%20ECS%20service%20is%20auto%20starrting%201%20task.png)

### 12c ECS service started 1 task
![ECS service auto started 1 task](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/12c%20ECS%20service%20auto%20started%201%20task.png)

### 12d Task was created automatically
![Task was auto created](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/12d%20Task%20was%20auto%20created.png)

### 12e The new task's IP is registered in the target group automatically
![New task's IP is auto registered in the target group](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/12e%20New%20Tasks%20IP%20is%20auto%20registered%20in%20the%20target%20group.png)

### 13a Generating a load stress test
![Generating load stress](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/13a%20Generating%20load%20stress.png)

### 13a.1 Monitoring shows the load spike
![Monitoring shows the load spike](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/13a.1%2021a1%20Monitoring%20shows%20the%20load%20spike.png)

### 13b The service detected the stress and started scaling
![Service detected the stress and is auto-scaling](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/13b%20Services%20detected%20the%20stress%20and%20is%20auto-scaling.png)

### 13c Autoscaling started 3 tasks
![Service started 3 tasks with auto scaling](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/13c%20services%20started%203%20tasks%20with%20auto%20scaling.png)

### 13d Autoscaling started 4 tasks
![Autoscaling started 4 tasks](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/13d%20Autoscaling%20started%204%20tasks.png)

### 13e The 4 new targets were registered automatically
![4 new targets were also auto registered](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/13e%204%20new%20targets%20were%20also%20auto%20registered.png)

### 14a Setting up deployments to pick up the latest image automatically (Continuous Deployment)
![Making the deployments auto deploy the recent images](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/14a%20Making%20the%20deployments%20auto%20deploy%20the%20recent%20images.png)

### 14b Adding a policy
![Adding policy](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/14b%20adding%20policy.png)

### 14c Adding the ECS deployment permission
![Adding ECS deployment permission](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/14c%20adding%20ECS%20deployment%20permission.png)

### 14d Editing the inline policy
![Inline policy editing](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/14d%20Inline%20policy%20editing.png)

### 14e New policy added
![New policy added](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/14e%20New%20policy%20added.png)

### 15a Created a new function for auto deployment
![Create a new function for auto deployment](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/15a%20Create%20a%20new%20function%20for%20auto%20deployment.png)

### 15b Added the auto-deploy ECS role
![Adding the autodeploy ECS role](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/15b%20Adding%20the%20autodeploy%20ECS%20role.png)

### 15c Wrote the Lambda code
![Created the Lambda code](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/15c%20Created%20the%20lambda%20code.png)

### 15d Deployed and tested the code
![Deployed and tested the code](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/15d%20Deployed%20and%20tested%20the%20code.png)

### 16a Created a rule in EventBridge for ECR
![Create a rule in EventBridge for ECR](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/16a%20Create%20a%20rule%20in%20eventbridge%20for%20ecr.png)

### 16b Custom event pattern
![Custom event pattern](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/16b%20Custom%20event%20pattern.png)

### 16c Selected the target
![Select targets](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/16c%20Select%20targets.png)

### 16d Created the rule
![Create the rule](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/16d%20Create%20the%20rule.png)


# 17 Setting up Github to push the later versions automatically (Continuous Integration)

### 17a Creating an Identity Provider for an IAM role
![Creating an Identity Provider for an IAM role](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/17a%20Creating%20an%20Identity%20Provider%20for%20an%20IAM%20role.png)

### 17b Creating a role in IAM for Github so that github can see the previous docker image versions
![Creating a role in IAM for Github so that github can see the previous docker image versions](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/17b%20Creating%20a%20role%20in%20IAM%20for%20Github%20so%20that%20github%20can%20see%20the%20previous%20docker%20image%20versions.png)

### 17b.2 Creating custom Policy
![Creating custom Policy](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/17b.2%20Creating%20custom%20Policy.png)

### 17c We will test the auto deployment
![We will test the auto deployment](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/17c%20We%20will%20test%20the%20auto%20deployment.png)

### 17c.2 Pushed the updated code to github
![Pushed the updated code to github](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/17c.2%20Pushed%20the%20updated%20code%20to%20github.png)

### 17d GitActions has started
![GitActions has started](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/17d%20GitActions%20has%20started.png)

### 17e GitActions has successfully pushed the new image with tag v4 to the ECR
![GitActions has successfully pushed the new image with tag v4 to the ECR](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/17e%20GitActions%20has%20successfully%20pushed%20the%20new%20image%20with%20tag%20v4%20to%20the%20ECR.png)

# 18 Verifying the CI/CD live

### 18a The service is provisioning the new image
![Service is provisioning the new image](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/18a%20Services%20is%20provisioning%20the%20new%20image.png)

### 18b New container has been created
![New container has been created](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/18b%20New%20container%20has%20been%20created.png)

### 18c Continuous deployment works
![Continuous deployment works](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/18c%20The%20Continous%20Deploymnet%20Works%20now.png)

### 18d The old container task is deactivated automatically
![The old container task is also auto deactivating](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/18d%20The%20old%20container%20task%20is%20also%20auto%20deactivating.png)

### 18e Load balancer and CloudFront update automatically too
![Load balancer and CloudFront are also auto updated](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/18e%20Loadbalancer%20and%20cloudfront%20is%20also%20auto%20updated.png)

### 18f Everything works
![Everything works](https://github.com/Dpk808/FastAPI-backend-aws/blob/main/Screenshots/18f%20Everything%20works.png)
