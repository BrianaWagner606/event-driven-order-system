variable "aws_region"   { default = "us-east-1" }
variable "environment"  { default = "dev" }
variable "project_name" { default = "order-system" }
variable "alert_email"  {
  type        = string
  description = "Email address for order confirmation SNS notifications"
}
