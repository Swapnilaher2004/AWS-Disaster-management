
# Find available Availability Zones in the selected region
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  availability_zones = slice(
    data.aws_availability_zones.available.names,
    0,
    var.availability_zone_count
  )

  public_subnets = {
    for index, cidr in var.public_subnet_cidrs :
    "public-${index + 1}" => {
      cidr = cidr
      az   = local.availability_zones[index]
    }
  }

  app_subnets = {
    for index, cidr in var.app_subnet_cidrs :
    "app-${index + 1}" => {
      cidr = cidr
      az   = local.availability_zones[index]
    }
  }

  database_subnets = {
    for index, cidr in var.database_subnet_cidrs :
    "database-${index + 1}" => {
      cidr = cidr
      az   = local.availability_zones[index]
    }
  }

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
    }
  )
}

# VPC
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-vpc"
  })
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-igw"
  })
}

# Public subnets
resource "aws_subnet" "public" {
  for_each = local.public_subnets

  vpc_id                  = aws_vpc.main.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}"
    Tier = "Public"
  })
}

# Private application subnets
resource "aws_subnet" "app" {
  for_each = local.app_subnets

  vpc_id                  = aws_vpc.main.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = false

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}"
    Tier = "Application"
  })
}

# Private database subnets
resource "aws_subnet" "database" {
  for_each = local.database_subnets

  vpc_id                  = aws_vpc.main.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = false

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}"
    Tier = "Database"
  })
}

# Public route table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-public-rt"
  })
}

# Public route: send internet traffic through the Internet Gateway
resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

# Associate public subnets with the public route table
resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# Elastic IPs for NAT Gateways
resource "aws_eip" "nat" {
  for_each = var.enable_nat_gateways ? local.public_subnets : {}

  domain = "vpc"

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-nat-eip"
  })
}

# NAT Gateways: one in each public subnet
resource "aws_nat_gateway" "main" {
  for_each = var.enable_nat_gateways ? local.public_subnets : {}

  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.public[each.key].id

  depends_on = [
    aws_internet_gateway.main
  ]

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-nat"
  })
}

# Private application route tables: one per AZ
resource "aws_route_table" "app" {
  for_each = local.app_subnets

  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-rt"
  })
}

# Application subnet default route through its AZ's NAT Gateway
resource "aws_route" "app_internet" {
  for_each = var.enable_nat_gateways ? local.app_subnets : {}

  route_table_id         = aws_route_table.app[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main["public-${tonumber(split("-", each.key)[1])}"].id
}

# Associate application subnets with their route tables
resource "aws_route_table_association" "app" {
  for_each = aws_subnet.app

  subnet_id      = each.value.id
  route_table_id = aws_route_table.app[each.key].id
}

# Database route tables: no default internet route
resource "aws_route_table" "database" {
  for_each = local.database_subnets

  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-rt"
  })
}

# Associate database subnets with their route tables
resource "aws_route_table_association" "database" {
  for_each = aws_subnet.database

  subnet_id      = each.value.id
  route_table_id = aws_route_table.database[each.key].id
}
