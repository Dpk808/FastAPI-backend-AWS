variable "region" {
  type    = string
  default = "us-east-1"
}

variable "availability_zones" {
  description = "AZs whose default-VPC subnets are used (ALB needs at least 2)."
  type        = list(string)
  default     = ["us-east-1e", "us-east-1f"]
}

# ---- Names (defaults match your working setup) ----
variable "ecr_repo_name" {
  type    = string
  default = "fastapi-backend"
}

variable "cluster_name" {
  type    = string
  default = "fastapi-cluster-three"
}

variable "service_name" {
  type    = string
  default = "fastapi-re2-service-sec3"
}

variable "task_family" {
  type    = string
  default = "fastapi-re2"
}

variable "container_name" {
  type    = string
  default = "fastapi-container-re2"
}

variable "container_port" {
  type    = number
  default = 8000
}

variable "secret_name" {
  type    = string
  default = "fastapi/supabase/database-url"
}

# ---- Sizing ----
variable "task_cpu" {
  type    = number
  default = 2048
}

variable "task_memory" {
  type    = number
  default = 4096
}

variable "image_tag" {
  type    = string
  default = "latest"
}

# ---- Scaling ----
variable "desired_count" {
  description = "Initial task count. Later changes are ignored by Terraform (autoscaling owns it)."
  type        = number
  default     = 1
}

variable "min_capacity" {
  description = "Autoscaling minimum. Set to 0 to allow scale-to-zero."
  type        = number
  default     = 1
}

variable "max_capacity" {
  type    = number
  default = 6
}

variable "cpu_target" {
  type    = number
  default = 70
}

variable "scale_out_cooldown" {
  type    = number
  default = 60
}

variable "scale_in_cooldown" {
  type    = number
  default = 180
}

# ---- Secret ----
variable "database_url" {
  description = "Supabase/Postgres connection string. Pass via TF_VAR_database_url, never commit it."
  type        = string
  sensitive   = true
}

# ---- CI/CD ----
variable "lambda_runtime" {
  description = "Lambda Python runtime. If your region rejects it, use python3.13."
  type        = string
  default     = "python3.15"
}
