output "s3_bucket_info" {
  value = <<-S3INFO
# s3 bucket where content is stored for cwan_poll: ${aws_s3_bucket.s3_bucket.bucket}
S3INFO
}

output "dynamo_db_info" {
  value = <<-DBINFO
# dynamodb table where content is stored for event_push: ${aws_dynamodb_table.event_push_dynamodb_table.arn}
DBINFO
}

output "api_login_info" {
  value = <<-APILOGIN
# api username: ${random_string.http_auth_secret_username.result}
# api password: ${random_string.http_auth_secret_password.result}
# api endpoint: ${aws_apigatewayv2_api.http_auth_api.api_endpoint}
# REPLACE core-network-12345678901234567 with your core-network-id
# REPLACE production with your segment name

# example curl for cwan_poll: curl -u ${random_string.http_auth_secret_username.result}:${random_string.http_auth_secret_password.result} ${aws_apigatewayv2_api.http_auth_api.api_endpoint}/core-network-12345678901234567-production-segment-vpc-cidrs.txt

# example curl for event_push: curl -u ${random_string.http_auth_secret_username.result}:${random_string.http_auth_secret_password.result} ${aws_apigatewayv2_api.http_auth_api.api_endpoint}/core-network-12345678901234567/production
APILOGIN
}

output "example_fgt_ext_resource_config_cwan_poll" {
  value = <<-FGTCONFIG1
# example fgt config for cwan_poll content delivered by s3, api_gw, & lambda
# REPLACE core-network-12345678901234567 with your core-network-id
# REPLACE production with your segment name

config system external-resource
edit "cwan-poll-production"
set type address
set username ${random_string.http_auth_secret_username.result}
set password ${random_string.http_auth_secret_password.result}
set resource ${aws_apigatewayv2_api.http_auth_api.api_endpoint}/core-network-12345678901234567-production-segment-vpc-cidrs.txt
set refresh-rate 1
next
end
FGTCONFIG1
}


output "example_fgt_ext_resource_config_cwan_event_push" {
  value = <<-FGTCONFIG2
# example fgt config for event_push content delivered by api_gw & lambda
# REPLACE core-network-12345678901234567 with your core-network-id
# REPLACE production with your segment name

config system external-resource
edit "cwan-event-push-production"
set type address
set username ${random_string.http_auth_secret_username.result}
set password ${random_string.http_auth_secret_password.result}
set resource ${aws_apigatewayv2_api.http_auth_api.api_endpoint}/core-network-12345678901234567/production
set refresh-rate 1
next
end
FGTCONFIG2
}