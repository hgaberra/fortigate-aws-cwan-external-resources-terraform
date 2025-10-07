/*
Please update the example values here to override the default values in variables.tf.
Any variables in variables.tf can be overriden here.
Overriding variables here keeps the variables.tf as a clean local reference.
*/

# Provide the credentials to access the AWS account
access_key = ""
secret_key = ""

# Specify a prefix to use for naming resources
tag_name_prefix = "cwan-autom8"

# Provide an email address to receive alerts published to an sns topic
email_for_sns = ""

# Specify the region and AZs to use
region = "us-west-2"
