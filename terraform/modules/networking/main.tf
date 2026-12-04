# --------------------------------------------------
# ShopEase VPC
#
# Three tiers across two Availability Zones:
#   public   - ALB, NAT Gateways, bastion
#   app      - application instances, no inbound internet
#   database - RDS only, no route to the internet at all
# --------------------------------------------------

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  availability_zones = slice(
    data.aws_availability_zones.available.names,
    0,
    var.availability_zone_count
  )

  # Subnet keys are padded ("public-1") so that sorting the map
  # keys always returns the subnets in Availability Zone order.
  public_subnets = {
    for index, cidr in var.public_subnet_cidrs :
    format("public-%d", index + 1) => {
      cidr  = cidr
      az    = local.availability_zones[index]
      index = index
    }
  }

  app_subnets = {
    for index, cidr in var.app_subnet_cidrs :
    format("app-%d", index + 1) => {
      cidr  = cidr
      az    = local.availability_zones[index]
      index = index
    }
  }

  database_subnets = {
    for index, cidr in var.database_subnet_cidrs :
    format("database-%d", index + 1) => {
      cidr  = cidr
      az    = local.availability_zones[index]
      index = index
    }
  }

  # With single_nat_gateway every private subnet routes through
  # the NAT in the first public subnet; otherwise each AZ uses
  # the NAT Gateway that lives in its own AZ.
  nat_gateway_subnets = (
    var.enable_nat_gateways
    ? (
      var.single_nat_gateway
      ? { "public-1" = local.public_subnets["public-1"] }
      : local.public_subnets
    )
    : {}
  )

  common_tags = merge(
    var.common_tags,
    {
      Project   = var.project_name
      ManagedBy = "Terraform"
    }
  )
}

# --------------------------------------------------
# VPC and Internet Gateway
# --------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-vpc"
  })
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-igw"
  })
}

# --------------------------------------------------
# Subnets
# --------------------------------------------------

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

# --------------------------------------------------
# Public routing
# --------------------------------------------------

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-public-rt"
  })
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# --------------------------------------------------
# NAT Gateways
# --------------------------------------------------

resource "aws_eip" "nat" {
  for_each = local.nat_gateway_subnets

  domain = "vpc"

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-nat-eip"
  })

  depends_on = [aws_internet_gateway.main]
}

resource "aws_nat_gateway" "main" {
  for_each = local.nat_gateway_subnets

  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.public[each.key].id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-nat"
  })

  depends_on = [aws_internet_gateway.main]
}

# --------------------------------------------------
# Private application routing
# One route table per AZ so each AZ can fail independently.
# --------------------------------------------------

resource "aws_route_table" "app" {
  for_each = local.app_subnets

  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-rt"
  })
}

resource "aws_route" "app_internet" {
  for_each = var.enable_nat_gateways ? local.app_subnets : {}

  route_table_id         = aws_route_table.app[each.key].id
  destination_cidr_block = "0.0.0.0/0"

  nat_gateway_id = (
    var.single_nat_gateway
    ? aws_nat_gateway.main["public-1"].id
    : aws_nat_gateway.main[format("public-%d", each.value.index + 1)].id
  )
}

resource "aws_route_table_association" "app" {
  for_each = aws_subnet.app

  subnet_id      = each.value.id
  route_table_id = aws_route_table.app[each.key].id
}

# --------------------------------------------------
# Database routing
# Deliberately isolated: local VPC routes only, no NAT, no IGW.
# --------------------------------------------------

resource "aws_route_table" "database" {
  for_each = local.database_subnets

  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${each.key}-rt"
  })
}

resource "aws_route_table_association" "database" {
  for_each = aws_subnet.database

  subnet_id      = each.value.id
  route_table_id = aws_route_table.database[each.key].id
}

# --------------------------------------------------
# Network ACLs
#
# Security groups are stateful and do the fine-grained work.
# These NACLs are a stateless second layer: they keep the
# database tier unreachable from anywhere except the VPC, and
# they are kept deliberately simple so that normal traffic,
# including NAT return traffic on ephemeral ports, is never
# silently dropped.
# --------------------------------------------------

resource "aws_network_acl" "public" {
  count = var.enable_network_acls ? 1 : 0

  vpc_id     = aws_vpc.main.id
  subnet_ids = [for subnet in aws_subnet.public : subnet.id]

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-public-nacl"
    Tier = "Public"
  })
}

resource "aws_network_acl_rule" "public_inbound" {
  for_each = var.enable_network_acls ? {
    "100" = { from = 80, to = 80, protocol = "tcp", cidr = "0.0.0.0/0" }
    "110" = { from = 443, to = 443, protocol = "tcp", cidr = "0.0.0.0/0" }
    "120" = { from = 1024, to = 65535, protocol = "tcp", cidr = "0.0.0.0/0" }
    "130" = { from = 0, to = 0, protocol = "-1", cidr = var.vpc_cidr }
  } : {}

  network_acl_id = aws_network_acl.public[0].id
  rule_number    = tonumber(each.key)
  egress         = false
  protocol       = each.value.protocol
  rule_action    = "allow"
  cidr_block     = each.value.cidr
  from_port      = each.value.protocol == "-1" ? null : each.value.from
  to_port        = each.value.protocol == "-1" ? null : each.value.to
}

resource "aws_network_acl_rule" "public_outbound" {
  count = var.enable_network_acls ? 1 : 0

  network_acl_id = aws_network_acl.public[0].id
  rule_number    = 100
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
}

resource "aws_network_acl" "app" {
  count = var.enable_network_acls ? 1 : 0

  vpc_id     = aws_vpc.main.id
  subnet_ids = [for subnet in aws_subnet.app : subnet.id]

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-app-nacl"
    Tier = "Application"
  })
}

resource "aws_network_acl_rule" "app_inbound" {
  for_each = var.enable_network_acls ? {
    # Anything inside the VPC: ALB health checks, bastion SSH, EFS.
    "100" = { from = 0, to = 0, protocol = "-1", cidr = var.vpc_cidr }
    # Return traffic for outbound connections made through the NAT.
    "110" = { from = 1024, to = 65535, protocol = "tcp", cidr = "0.0.0.0/0" }
  } : {}

  network_acl_id = aws_network_acl.app[0].id
  rule_number    = tonumber(each.key)
  egress         = false
  protocol       = each.value.protocol
  rule_action    = "allow"
  cidr_block     = each.value.cidr
  from_port      = each.value.protocol == "-1" ? null : each.value.from
  to_port        = each.value.protocol == "-1" ? null : each.value.to
}

resource "aws_network_acl_rule" "app_outbound" {
  count = var.enable_network_acls ? 1 : 0

  network_acl_id = aws_network_acl.app[0].id
  rule_number    = 100
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
}

resource "aws_network_acl" "database" {
  count = var.enable_network_acls ? 1 : 0

  vpc_id     = aws_vpc.main.id
  subnet_ids = [for subnet in aws_subnet.database : subnet.id]

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-database-nacl"
    Tier = "Database"
  })
}

# The database tier only ever speaks to the VPC. No internet rule
# exists in either direction, which is what makes this tier
# "isolated" rather than merely "private".
resource "aws_network_acl_rule" "database_inbound" {
  count = var.enable_network_acls ? 1 : 0

  network_acl_id = aws_network_acl.database[0].id
  rule_number    = 100
  egress         = false
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
}

resource "aws_network_acl_rule" "database_outbound" {
  count = var.enable_network_acls ? 1 : 0

  network_acl_id = aws_network_acl.database[0].id
  rule_number    = 100
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
}

# --------------------------------------------------
# VPC Flow Logs
# --------------------------------------------------

resource "aws_cloudwatch_log_group" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name              = "/aws/vpc/${var.project_name}/flow-logs"
  retention_in_days = var.flow_log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-flow-logs"
  })
}

data "aws_iam_policy_document" "flow_logs_assume_role" {
  count = var.enable_flow_logs ? 1 : 0

  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name               = "${var.project_name}-vpc-flow-logs-role"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_assume_role[0].json

  tags = local.common_tags
}

data "aws_iam_policy_document" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  statement {
    effect = "Allow"

    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogGroups",
      "logs:DescribeLogStreams"
    ]

    resources = [
      aws_cloudwatch_log_group.flow_logs[0].arn,
      "${aws_cloudwatch_log_group.flow_logs[0].arn}:*"
    ]
  }
}

resource "aws_iam_role_policy" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name   = "${var.project_name}-vpc-flow-logs-policy"
  role   = aws_iam_role.flow_logs[0].id
  policy = data.aws_iam_policy_document.flow_logs[0].json
}

resource "aws_flow_log" "main" {
  count = var.enable_flow_logs ? 1 : 0

  vpc_id       = aws_vpc.main.id
  traffic_type = var.flow_log_traffic_type

  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.flow_logs[0].arn
  iam_role_arn         = aws_iam_role.flow_logs[0].arn

  max_aggregation_interval = 600

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-vpc-flow-log"
  })

  depends_on = [aws_iam_role_policy.flow_logs]
}
