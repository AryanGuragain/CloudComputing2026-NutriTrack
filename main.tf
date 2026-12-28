terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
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

  # Runs once at first boot: writes the app files, installs and starts it
  user_data = <<-EOT
    #!/bin/bash
    set -e
    mkdir -p /home/ec2-user/app
    cd /home/ec2-user/app
    echo "${base64gzip(file("${path.module}/app/app.py"))}" | base64 -d | gunzip > app.py
    echo "${base64gzip(file("${path.module}/app/index.html"))}" | base64 -d | gunzip > index.html
    echo "${base64gzip(file("${path.module}/app/requirements.txt"))}" | base64 -d | gunzip > requirements.txt
    echo "${base64gzip(file("${path.module}/app/nutrition.service"))}" | base64 -d | gunzip > /etc/systemd/system/nutrition.service
    dnf install -y python3-pip
    python3 -m venv venv
    venv/bin/pip install -r requirements.txt
    chown -R ec2-user:ec2-user /home/ec2-user/app
    systemctl enable --now nutrition
  EOT

  tags = { Name = "nutrition-server" }
}

output "app_url" {
  value = "http://${aws_instance.app.public_ip}"
}