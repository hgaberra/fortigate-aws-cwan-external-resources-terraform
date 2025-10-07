variable "access_key" {}
variable "secret_key" {}
variable "region" {
  description = "Provide a region"
}
variable "email_for_sns" {
  description = "Provide an email address to receive alerts published to an sns topic"
}
variable "tag_name_prefix" {
  type = string
  description = "Prefix to name objects"
}
