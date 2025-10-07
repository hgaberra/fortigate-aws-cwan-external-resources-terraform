import base64
import boto3
from boto3.dynamodb.conditions import Attr
from botocore.exceptions import ClientError
import json
import os

def lambda_handler(event, context):
    # Get credential info from secrets manager
    secret_name = os.environ.get('SECRET_NAME')
    session = boto3.session.Session()
    secmgr = session.client(service_name='secretsmanager', region_name=os.environ.get('AWS_REGION'))
    try:
        response = secmgr.get_secret_value(SecretId=secret_name)
    except Exception as error:
        return {'statusCode': 500, 'body': f'Error: {str(error)}'}
    secret = json.loads(response['SecretString'])
    USERNAME = secret['username']
    PASSWORD = secret['password']
        
    # Extract headers
    headers = event.get('headers', {})
    auth_header = headers.get('authorization') or headers.get('Authorization')

    if not auth_header or not auth_header.startswith('Basic '):
        return {
            'statusCode': 401,
            'headers': {'WWW-Authenticate': 'Basic'},
            'body': 'Unauthorized'
        }

    # Decode credentials
    encoded_credentials = auth_header.split(' ')[1]
    decoded_credentials = base64.b64decode(encoded_credentials).decode('utf-8')
    input_user, input_pass = decoded_credentials.split(':')

    if input_user != USERNAME or input_pass != PASSWORD:
        return {
            'statusCode': 401,
            'headers': {'WWW-Authenticate': 'Basic'},
            'body': 'Unauthorized'
        }

    # Get file path from URL
    path = event.get('rawPath', '/').lstrip('/')
    if not path:
        return {'statusCode': 400, 'body': 'Missing file path'}

    parts = path.strip("/").split("/")
    if len(parts) == 2 and 'core-network-' in path:
        try:
            # query info from dynamodb
            core_network_id = parts[0]
            segment_name = parts[1]
            print("Querying info from dynamodb: ", core_network_id, segment_name)
            table_name = os.environ['TABLE_NAME']
            dynamodb = boto3.resource('dynamodb')
            table = dynamodb.Table(table_name)
            response = table.scan(
                FilterExpression=Attr('core_network_id').eq(core_network_id) & Attr('segment_name').eq(segment_name),
                ProjectionExpression='vpc_cidrs'
            )
            items = response.get('Items', [])
            
            # Flatten vpc_cidrs from all items into a single list
            all_vpc_cidrs = []
            for item in items:
                vpc_cidrs = item.get('vpc_cidrs', [])
                if isinstance(vpc_cidrs, list):
                    all_vpc_cidrs.extend(vpc_cidrs)
                    all_vpc_cidrs = sorted(all_vpc_cidrs)

            return {
                'statusCode': 200,
                'body': '\n'.join(all_vpc_cidrs),
                'headers': {
                    'Content-Type': 'text/plain'
                }
            }
        except Exception as e:
            return {'statusCode': 500, 'body': f'Error: {str(e)}'}
    else:
        try:
            # Fetch file from S3
            BUCKET_NAME = os.environ['BUCKET_NAME']
            print("Fetching file from S3: ", BUCKET_NAME, path)
            client = boto3.client('s3')
            response = client.get_object(Bucket=BUCKET_NAME, Key=path)
            content = response['Body'].read().decode('utf-8')  # or return binary/base64 if it's a binary file

            return {
                'statusCode': 200,
                'body': content,
                'headers': {
                    'Content-Type': response['ContentType']
                }
            }
        except client.exceptions.NoSuchKey:
            return {'statusCode': 404, 'body': 'File not found'}
        except Exception as e:
            return {'statusCode': 500, 'body': f'Error: {str(e)}'}
