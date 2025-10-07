import boto3
import os
import logging
logger = logging.getLogger()
logger.setLevel(logging.INFO)

def get_vpc_attachment_segment_and_state(attachment_id, region):
    """
    Retrieves the SegmentName and State of a Cloud WAN VPC attachment.

    Parameters:
    - attachment_id (str): The ID of the VPC attachment.
    - region (str): AWS region where the attachment exists.

    Returns:
    - dict: Dictionary containing 'SegmentName' and 'State' if found, or error info.
    """
    client = boto3.client('networkmanager', region_name=region)

    try:
        response = client.get_vpc_attachment(
            AttachmentId=attachment_id
        )

        attachment = response.get('VpcAttachment', {})
        attachment_info = attachment.get('Attachment', {})
        return {
            'SegmentName': attachment_info.get('SegmentName', 'Unknown'),
            'State': attachment_info.get('State', 'Unknown')
        }

    except Exception as error:
        logger.error('<--!! Exception at get_vpc_attachment_segment_and_state: {}'.format(error))

def get_vpc_cidr(vpc_id, region):
    """
    Retrieves the CIDR block(s) of a given VPC.

    Parameters:
    - vpc_id (str): The ID of the VPC (e.g., 'vpc-0123456789abcdef0').
    - region (str): AWS region where the VPC exists.

    Returns:
    - dict: Dictionary containing the VPC ID and its CIDR block(s), or an error.
    """
    ec2 = boto3.client('ec2', region_name=region)

    try:
        response = ec2.describe_vpcs(VpcIds=[vpc_id])
        vpcs = response.get('Vpcs', [])
        if not vpcs:
            return {'error': f'VPC {vpc_id} not found.'}

        cidr_blocks = [assoc['CidrBlock'] for assoc in vpcs[0].get('CidrBlockAssociationSet', [])]
        return {
            'CidrBlocks': cidr_blocks
        }

    except Exception as error:
        logger.error('<--!! Exception at get_vpc_cidr: {}'.format(error))

def scan_and_update_table(time, table_name, region):
    dynamodb = boto3.client('dynamodb', region_name=region)
    paginator = dynamodb.get_paginator('scan')
    page_iterator = paginator.paginate(
        TableName=table_name,
        ProjectionExpression="attachment_id, core_network_id, attachment_state, segment_name"
    )

    for page in page_iterator:
        for item in page.get('Items', []):
            # Extract keys
            attachment_id = item['attachment_id']['S']
            core_network_id = item['core_network_id']['S']

            # dynamodb values
            db_attachment_state = item.get('attachment_state', {}).get('S')
            db_segment_name = item.get('segment_name', {}).get('S')

            # live values
            current = get_vpc_attachment_segment_and_state(attachment_id, region)
            if not current:
                continue  # No expectation for this entry

            current_attachment_state = current['State']
            current_segment_name = current['SegmentName']

            # Check for differences
            if db_attachment_state != current_attachment_state or db_segment_name != current_segment_name:
                logger.info('--> Updating item: {}'.format(attachment_id, core_network_id, time))
                logger.info('--> DB state: {} New state: {}'.format(db_attachment_state, current_attachment_state))
                logger.info('--> DB segment: {} New segment: {}'.format(db_segment_name, current_segment_name))

                # Build key
                key = {
                    'attachment_id': {'S': attachment_id},
                    'core_network_id': {'S': core_network_id}
                }

                # Build update expression and values
                update_expression = "SET attachment_state = :s, segment_name = :n, #t = :t"
                expression_values = {
                    ':s': {'S': current_attachment_state},
                    ':n': {'S': current_segment_name},
                    ':t': {'S': time}
                }

                # Use ExpressionAttributeNames to map the reserved word
                expression_attribute_names = {
                    '#t': 'time'
                }

                # Update item
                dynamodb.update_item(
                    TableName=table_name,
                    Key=key,
                    UpdateExpression=update_expression,
                    ExpressionAttributeValues=expression_values,
                    ExpressionAttributeNames=expression_attribute_names,
                    ConditionExpression='attribute_exists(attachment_id)',
                    ReturnValues="UPDATED_NEW"
                )

def publish_to_sns(topic_arn, subject, message, region):
    """
    Publishes a message to an AWS SNS topic.

    Parameters:
    - topic_arn (str): ARN of the SNS topic.
    - subject (str): Subject of the message.
    - message (str): Message body.
    - region_name (str): AWS region where the topic is located.

    Returns:
    - dict: Response from SNS publish action.
    """
    try:
        sns_client = boto3.client('sns', region_name=region)
        response = sns_client.publish(
            TopicArn=topic_arn,
            Subject=subject,
            Message=message
        )
        logger.info('--> Message published, Message ID:: {}'.format(response['MessageId']))
        return response
    except Exception as error:
        logger.error('<--!! Exception: {}'.format(error))
        return None

def lambda_handler(event, context):
    region = os.environ['AWS_REGION']
    bucket_name = os.environ['BUCKET_NAME']
    table_name = os.environ['TABLE_NAME']
    dynamodb = boto3.resource('dynamodb')
    table = dynamodb.Table(table_name)
    sns_topic_arn = os.environ['SNS_TOPIC']
    
    if 'source' in event and event['source'] == 'aws.networkmanager':
        logger.info('<-- Processing Network Manager Event: {}'.format(event))
    elif 'source' in event and event['source'] == 'aws.events' and 'Scheduled Event' == event['detail-type']:
        logger.info('<-- Processing Scheduled Event')
        scan_and_update_table(event['time'], table_name, region)
        logger.info('<-- Completed Scheduled Event')
        return None
    else:
        logger.error('<--!! Unexpected event and event source, returning None: {}'.format(event))
        return None
     
    if 'coreNetworkArn' in event['detail']:
        event_info = {}
        event_info['time'] = event['time']
        event_info['core_network_id'] = event['detail'].get('coreNetworkArn', []).split('/')[-1]
        event_info['attachment_id'] = event['detail'].get('attachmentArn', []).split('/')[-1]
        if event['detail'].get('changeType') == 'VPC_ATTACHMENT_CREATED':
            logger.info('<-- Processing VPC_ATTACHMENT_CREATED event')
            attachment_seg_state = get_vpc_attachment_segment_and_state(event_info['attachment_id'], region)
            event_info['vpc_id'] = event['detail'].get('vpcArn', []).split('/')[-1]
            event_info['attachment_state'] = attachment_seg_state['State']
            event_info['segment_name'] = attachment_seg_state['SegmentName']
            # lookup attachment state and segment name
            if  event_info['attachment_state'] != 'Unknown' and event_info['segment_name'] != 'Unknown':
                # lookup vpc cidr
                vpc_cidr = get_vpc_cidr(event_info['vpc_id'], region)
                event_info['vpc_cidrs'] = vpc_cidr['CidrBlocks']
                # add entry to dynamodb
                try:
                    response = table.put_item(
                        Item=event_info
                    )
                except Exception as error:
                    logger.error('<--!! Exception: {}'.format(error))
                    return None
                logger.info('<-- Processed event_info: {}'.format(event_info))
            else:
                logger.error('<--!! Error retrieving attachment state or segment: {}'.format(attachment_seg_state))
        elif event['detail'].get('changeType') == 'VPC_ATTACHMENT_DELETED':
            logger.info('<-- Processing VPC_ATTACHMENT_DELETED event')
            # remove entry from dynamodb
            try:
                response = table.delete_item(
                    Key={
                        'core_network_id': event_info['core_network_id'],
                        'attachment_id': event_info['attachment_id']
                    }
                )
            except Exception as error:
                logger.error('<--!! Exception: {}'.format(error))
                return None
            logger.info('<-- Processed event_info: {}'.format(event_info))
        else:
            logger.error('<--!! Unsupported event, need logic to handle other conditions')
