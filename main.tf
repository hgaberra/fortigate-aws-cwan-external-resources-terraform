provider "aws" {
  access_key = var.access_key
  secret_key = var.secret_key
  region = var.region
}

/*
Common resources used by the lambda functions
*/
resource "random_string" "name_suffix" {
  length = 8
  special = false
  numeric = true
  lower = true
  upper = false
}

resource "aws_s3_bucket" "s3_bucket" {
  bucket = "${var.tag_name_prefix}-s3-bucket-${random_string.name_suffix.result}"
  force_destroy = true
}

resource "aws_sns_topic" "sns_topic" {
  name = "${var.tag_name_prefix}-sns-topic-${random_string.name_suffix.result}"
}

resource "aws_sns_topic_subscription" "email_subscription" {
  count = var.email_for_sns == "" ? 0 : 1
  topic_arn = aws_sns_topic.sns_topic.arn
  protocol = "email"
  endpoint = var.email_for_sns
}

/*
HTTP Basic Authentication service using API GW, Lambda, Secrets Manager, and S3
Both cwan_poll and event_push solutions use this for a front end
*/
resource "aws_iam_role" "http_auth_iam_role" {
  name = "${var.tag_name_prefix}-http-auth-iam-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy" "http_auth_iam_role_policy" {
  role = aws_iam_role.http_auth_iam_role.id
  policy = <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "s3:ListBucket",
		"logs:CreateLogGroup",
		"logs:CreateLogStream",
		"logs:PutLogEvents"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
	      "sns:Publish"
      ],
      "Resource": "${aws_sns_topic.sns_topic.arn}"
    },
    {
      "Effect": "Allow",
      "Action": [
	      "dynamodb:Scan"
      ],
      "Resource": "${aws_dynamodb_table.event_push_dynamodb_table.arn}"
    },
    {
      "Effect": "Allow",
      "Action": [
		"s3:GetObject"
      ],
      "Resource": "${aws_s3_bucket.s3_bucket.arn}/*"
    },
    {
      "Effect": "Allow",
      "Action": [
		"secretsmanager:GetSecretValue"
      ],
      "Resource": "${aws_secretsmanager_secret.http_auth_lookup_secret.arn}"
    }
  ]
}
EOF
}

resource "random_string" "http_auth_secret_username" {
  length = 16
  special = false
  numeric = true
  lower = true
  upper = true
}

resource "random_string" "http_auth_secret_password" {
  length  = 16
  special = false
  numeric = true
  lower = true
  upper = true
}

resource "aws_secretsmanager_secret" "http_auth_lookup_secret" {
  name = "${var.tag_name_prefix}-http-auth-secret-${random_string.name_suffix.result}"
  description = "Secret for HTTP basic authentication service"
}

resource "aws_secretsmanager_secret_version" "http_auth_lookup_secret_version" {
  secret_id = aws_secretsmanager_secret.http_auth_lookup_secret.id
  secret_string = jsonencode({
    "username" = random_string.http_auth_secret_username.result,
    "password" = random_string.http_auth_secret_password.result
  })
}

resource "aws_cloudwatch_log_group" "http_auth_lambda_log_group" {
  name = "/aws/lambda/${var.tag_name_prefix}-http-auth-function"
}

data "archive_file" "http_auth_lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/http_auth"
  output_path = "${path.module}/http_auth_lambda.zip"
}

resource "aws_lambda_function" "http_auth_lambda_function" {
  filename = data.archive_file.http_auth_lambda_zip.output_path
  function_name = "${var.tag_name_prefix}-http-auth-function"
  role = aws_iam_role.http_auth_iam_role.arn
  handler = "handler.lambda_handler"
  source_code_hash = data.archive_file.http_auth_lambda_zip.output_base64sha256
  runtime = "python3.13"
  timeout = 30

  environment {
    variables = {
      BUCKET_NAME = aws_s3_bucket.s3_bucket.bucket
	  SECRET_NAME = aws_secretsmanager_secret.http_auth_lookup_secret.id
	  TABLE_NAME = aws_dynamodb_table.event_push_dynamodb_table.arn
	  SNS_TOPIC = aws_sns_topic.sns_topic.arn
    }
  }
}

resource "aws_apigatewayv2_api" "http_auth_api" {
  name = "${var.tag_name_prefix}-http-auth-api"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "http_auth_api_lambda_integration" {
  api_id = aws_apigatewayv2_api.http_auth_api.id
  integration_type = "AWS_PROXY"
  integration_uri  = aws_lambda_function.http_auth_lambda_function.invoke_arn
  integration_method = "POST"
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "http_auth_api_route" {
  api_id = aws_apigatewayv2_api.http_auth_api.id
  route_key = "GET /{proxy+}"
  target = "integrations/${aws_apigatewayv2_integration.http_auth_api_lambda_integration.id}"
}

resource "aws_apigatewayv2_stage" "http_auth_api_stage" {
  api_id = aws_apigatewayv2_api.http_auth_api.id
  name = "$default"
  auto_deploy = true
}

resource "aws_lambda_permission" "http_auth_api_envoke_lambda_permission" {
  statement_id = "AllowAPIGatewayInvoke"
  action = "lambda:InvokeFunction"
  function_name = aws_lambda_function.http_auth_lambda_function.arn
  principal = "apigateway.amazonaws.com"
  source_arn = "${aws_apigatewayv2_api.http_auth_api.execution_arn}/*/GET/*"
}

/*
Poll for VPC CIDRs for all VPC Attachments by SegmentName service using Lambda, S3, and Event Bridge (ie CloudWatch)
*/
resource "aws_iam_role" "cwan_poll_iam_role" {
  name = "${var.tag_name_prefix}-cwan-poll-iam-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy" "cwan_poll_iam_role_policy" {
  role = aws_iam_role.cwan_poll_iam_role.id
  policy = <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
  		"s3:ListBucket",
  		"logs:CreateLogGroup",
  		"logs:CreateLogStream",
  		"logs:PutLogEvents"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
	      "sns:Publish"
      ],
      "Resource": "${aws_sns_topic.sns_topic.arn}"
    },
    {
      "Effect": "Allow",
      "Action": [
		"s3:PutObject"
      ],
      "Resource": "${aws_s3_bucket.s3_bucket.arn}/*"
    },
    {
      "Effect": "Allow",
      "Action": [
		"ec2:DescribeVpcs",
		"networkmanager:GetCoreNetwork",
		"networkmanager:ListAttachments",
		"networkmanager:ListCoreNetworks"
      ],
      "Resource": "*"
    }
  ]
}
EOF
}

resource "aws_cloudwatch_log_group" "cwan_poll_lambda_log_group" {
  name = "/aws/lambda/${var.tag_name_prefix}-cwan-poll-function"
}

data "archive_file" "cwan_poll_lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/cwan_poll"
  output_path = "${path.module}/cwan_poll_lambda.zip"
}

resource "aws_lambda_function" "cwan_poll_lambda_function" {
  filename = data.archive_file.cwan_poll_lambda_zip.output_path
  function_name = "${var.tag_name_prefix}-cwan-poll-function"
  role = aws_iam_role.cwan_poll_iam_role.arn
  handler = "handler.lambda_handler"
  source_code_hash = data.archive_file.cwan_poll_lambda_zip.output_base64sha256
  runtime = "python3.13"
  timeout = 600

  environment {
    variables = {
      BUCKET_NAME = aws_s3_bucket.s3_bucket.bucket
	  SNS_TOPIC = aws_sns_topic.sns_topic.arn
    }
  }
}

resource "aws_cloudwatch_event_rule" "cwan_poll_cloudwatch_scheduled_event" {
  name = "${var.tag_name_prefix}-cwan-poll-cloudwatch-scheduled-event-rule"
  description = "Triggers Lambda every five minutes"
  schedule_expression = "rate(5 minutes)"
}

resource "aws_cloudwatch_event_target" "cwan_poll_cloudwatch_scheduled_event_target" {
  rule = aws_cloudwatch_event_rule.cwan_poll_cloudwatch_scheduled_event.name
  target_id = "${var.tag_name_prefix}-cwan-poll-function"
  arn = aws_lambda_function.cwan_poll_lambda_function.arn
}

resource "aws_lambda_permission" "cwan_poll_cloudwatch_envoke_lambda_permission" {
  statement_id = "AllowExecutionFromEventBridge"
  action = "lambda:InvokeFunction"
  function_name = aws_lambda_function.cwan_poll_lambda_function.function_name
  principal = "events.amazonaws.com"
  source_arn = aws_cloudwatch_event_rule.cwan_poll_cloudwatch_scheduled_event.arn
}

/*
Push VPC CIDRs for VPC Attachments by notification service using Lambda, DynamoDB, and Event Bridge (ie CloudWatch)
*/
resource "aws_iam_role" "event_push_iam_role" {
  name = "${var.tag_name_prefix}-event-push-iam-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy" "event_push_iam_role_policy" {
  role = aws_iam_role.event_push_iam_role.id
  policy = <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
    		"logs:CreateLogGroup",
    		"logs:CreateLogStream",
    		"logs:PutLogEvents"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
	      "sns:Publish"
      ],
      "Resource": "${aws_sns_topic.sns_topic.arn}"
    },
    {
      "Effect": "Allow",
      "Action": [
	      "dynamodb:PutItem",
	      "dynamodb:UpdateItem",
	      "dynamodb:DeleteItem",
	      "dynamodb:Scan"
      ],
      "Resource": "${aws_dynamodb_table.event_push_dynamodb_table.arn}"
    },
    {
      "Effect": "Allow",
      "Action": [
		"ec2:DescribeVpcs",
		"networkmanager:GetVpcAttachment"
      ],
      "Resource": "*"
    }
  ]
}
EOF
}

resource "aws_dynamodb_table" "event_push_dynamodb_table" {
  name = "${var.tag_name_prefix}-event-push-dynamodb-table"
  billing_mode = "PAY_PER_REQUEST"
  hash_key = "attachment_id"
  range_key = "core_network_id"
  attribute {
    name = "attachment_id"
    type = "S"
  }
  attribute {
    name = "core_network_id"
    type = "S"
  }

  tags = {
    Name = "${var.tag_name_prefix}-event-push-dynamodb-table"
  }
}

resource "aws_cloudwatch_log_group" "event_push_lambda_log_group" {
  name = "/aws/lambda/${var.tag_name_prefix}-event-push-function"
}

data "archive_file" "event_push_lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/event_push"
  output_path = "${path.module}/event_push_lambda.zip"
}

resource "aws_lambda_function" "event_push_lambda_function" {
  filename = data.archive_file.event_push_lambda_zip.output_path
  function_name = "${var.tag_name_prefix}-event-push-function"
  role = aws_iam_role.event_push_iam_role.arn
  handler = "handler.lambda_handler"
  source_code_hash = data.archive_file.event_push_lambda_zip.output_base64sha256
  runtime = "python3.13"
  timeout = 600

  environment {
    variables = {
      BUCKET_NAME = aws_s3_bucket.s3_bucket.bucket
	  TABLE_NAME = aws_dynamodb_table.event_push_dynamodb_table.arn
	  SNS_TOPIC = aws_sns_topic.sns_topic.arn
    }
  }
}

resource "aws_cloudwatch_event_rule" "event_push_cloudwatch_networkmanager_event" {
  name = "${var.tag_name_prefix}-event-push-cloudwatch-networkmanager-event-rule"
  description = "Triggered when a new Cloud WAN attachment is created"
  event_pattern = jsonencode({
    "source": ["aws.networkmanager"],
    "detail-type": ["Network Manager Topology Change"],
	"detail": {
	    "changeType": ["VPC_ATTACHMENT_CREATED", "VPC_ATTACHMENT_DELETED"]
	  }
  })
}

resource "aws_cloudwatch_event_target" "event_push_cloudwatch_networkmanager_event_target" {
  rule = aws_cloudwatch_event_rule.event_push_cloudwatch_networkmanager_event.name
  target_id = "${var.tag_name_prefix}-event-push-function"
  arn = aws_lambda_function.event_push_lambda_function.arn
}

resource "aws_lambda_permission" "event_push_cloudwatch_envoke_lambda_permission1" {
  statement_id = "AllowExecutionFromEventBridgeNetworkManager"
  action = "lambda:InvokeFunction"
  function_name = aws_lambda_function.event_push_lambda_function.function_name
  principal = "events.amazonaws.com"
  source_arn = aws_cloudwatch_event_rule.event_push_cloudwatch_networkmanager_event.arn
}

resource "aws_cloudwatch_event_rule" "event_push_cloudwatch_scheduled_event" {
  name = "${var.tag_name_prefix}-event-push-cloudwatch-scheduled-event-rule"
  description = "Triggers Lambda every ten minutes"
  schedule_expression = "rate(10 minutes)"
}

resource "aws_cloudwatch_event_target" "event_push_cloudwatch_scheduled_event_target" {
  rule = aws_cloudwatch_event_rule.event_push_cloudwatch_scheduled_event.name
  target_id = "${var.tag_name_prefix}-event-push-function"
  arn = aws_lambda_function.event_push_lambda_function.arn
}

resource "aws_lambda_permission" "event_push_cloudwatch_envoke_lambda_permission2" {
  statement_id = "AllowExecutionFromEventBridgeScheduled"
  action = "lambda:InvokeFunction"
  function_name = aws_lambda_function.event_push_lambda_function.function_name
  principal = "events.amazonaws.com"
  source_arn = aws_cloudwatch_event_rule.event_push_cloudwatch_scheduled_event.arn
}
