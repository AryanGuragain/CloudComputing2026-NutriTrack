terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = "nutrition-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "nutrition-igw" }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true
  tags                    = { Name = "nutrition-public" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = { Name = "nutrition-routes" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "web" {
  name        = "nutrition-web"
  description = "Allow HTTP"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "app" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.web.id]
  iam_instance_profile        = "LabInstanceProfile"
  user_data_replace_on_change = true
  depends_on                  = [aws_route_table_association.public]

  # Lets the container read the instance's temporary AWS credentials
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  # First boot: install Docker, write the files, build the image, run the container
  user_data = <<-EOT
    #!/bin/bash
    set -e
    dnf install -y docker
    systemctl enable --now docker
    mkdir -p /home/ec2-user/app
    cd /home/ec2-user/app
    echo "${base64gzip(file("${path.module}/app/app.py"))}" | base64 -d | gunzip > app.py
    echo "${base64gzip(file("${path.module}/app/index.html"))}" | base64 -d | gunzip > index.html
    echo "${base64gzip(file("${path.module}/app/requirements.txt"))}" | base64 -d | gunzip > requirements.txt
    echo "${base64gzip(file("${path.module}/app/Dockerfile"))}" | base64 -d | gunzip > Dockerfile
    docker build -t nutritrack .
    docker run -d --name nutritrack --restart unless-stopped -p 80:8000 -e AWS_DEFAULT_REGION=us-east-1 -e REPORT_FUNCTION=${aws_lambda_function.report.function_name} nutritrack
  EOT

  tags = { Name = "nutrition-server" }
}

# ---- Reports: S3, DynamoDB and Lambda ----
data "aws_iam_role" "lab" {
  name = "LabRole"
}

# The Learner Lab blocks an S3 call that aws_s3_bucket makes, so the CLI creates the bucket
data "aws_caller_identity" "current" {}

locals {
  report_bucket = "nutritrack-reports-${data.aws_caller_identity.current.account_id}"
}

resource "terraform_data" "reports_bucket" {
  input = local.report_bucket

  provisioner "local-exec" {
    command = "aws s3 mb s3://${self.input} --region us-east-1 && aws s3api put-public-access-block --bucket ${self.input} --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
  }

  # Empties and deletes the bucket on terraform destroy
  provisioner "local-exec" {
    when    = destroy
    command = "aws s3 rb s3://${self.output} --force"
  }
}

resource "aws_dynamodb_table" "reports" {
  name         = "nutritrack-reports"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "created"

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "created"
    type = "S"
  }
}

data "archive_file" "report" {
  type        = "zip"
  source_file = "${path.module}/lambda/report.py"
  output_path = "${path.module}/report.zip"
}

resource "aws_lambda_function" "report" {
  function_name    = "nutritrack-report"
  role             = data.aws_iam_role.lab.arn
  runtime          = "python3.13"
  handler          = "report.handler"
  filename         = data.archive_file.report.output_path
  source_code_hash = data.archive_file.report.output_base64sha256
  timeout          = 10

  environment {
    variables = {
      BUCKET = terraform_data.reports_bucket.output
      TABLE  = aws_dynamodb_table.reports.name
    }
  }
}

output "report_bucket" {
  value = terraform_data.reports_bucket.output
}

output "app_url" {
  value = "http://${aws_instance.app.public_ip}"
}