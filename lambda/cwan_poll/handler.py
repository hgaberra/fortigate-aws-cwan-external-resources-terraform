import boto3
import os
import logging
logger = logging.getLogger()
logger.setLevel(logging.INFO)

def get_core_network_ids(region_name):
    """
    Retrieves a list of core network IDs in the specified region.

    Parameters:
        region_name (str): AWS region to search for core networks.

    Returns:
        List[str]: List of core network IDs.
    """
    client = boto3.client('networkmanager', region_name=region_name)
    core_network_ids = []
    next_token = None

    try:
        while True:
            params = {}
            if next_token:
                params['NextToken'] = next_token

            response = client.list_core_networks(**params)
            for network in response.get('CoreNetworks', []):
                core_network_id = network.get('CoreNetworkId')
                if core_network_id:
                    core_network_ids.append(core_network_id)

            next_token = response.get('NextToken')
            if not next_token:
                break
    except Exception as error:
        logger.error('<--!! Exception at get_core_network_ids: {}'.format(error))

    return core_network_ids

def get_segments(core_network_id, region_name):
    """
    Retrieves a list of segment names for a given core network ID.

    Parameters:
        core_network_id (str): The core network ID.
        region_name (str): AWS region where the core network exists.

    Returns:
        List[str]: List of segment names, or empty list if none found or on error.
    """
    client = boto3.client('networkmanager', region_name=region_name)

    try:
        response = client.get_core_network(CoreNetworkId=core_network_id)
        segments = response.get('CoreNetwork', {}).get('Segments', [])
        return [segment['Name'] for segment in segments]
    except Exception as error:
        logger.error('<--!! Exception at get_segments: {}'.format(error))
        return []

def get_vpcid_for_vpc_attachments_by_segment(core_network_id, segment_name, region_name):
    """
    Retrieves a list of VPC IDs for VPC attachment IDs for a given core network ID and segment name value.
    
    Parameters:
        core_network_id (str): The core network ID to search attachments under.
        segment_name (str): The value of the 'segment' tag to filter attachments.
        region_name (str): AWS region to target.
    
    Returns:
        List[str]: A list of matching VPC attachment IDs.
    """
    client = boto3.client('networkmanager', region_name=region_name)
    vpc_ids = []
    next_token = None

    while True:
        params = {
            'CoreNetworkId': core_network_id
        }
        if next_token:
            params['NextToken'] = next_token

        response = client.list_attachments(**params)

        for attachment in response.get('Attachments', []):
            if attachment.get('AttachmentType') != 'VPC':
                continue  # Skip non-VPC attachments
            if attachment.get('SegmentName') != segment_name:
                continue  # Skip attachments not in the specified segment

            resource_arn = attachment.get('ResourceArn')
            if resource_arn:
                vpc_id = resource_arn.split('/')[-1]
                vpc_ids.append(vpc_id)

        next_token = response.get('NextToken')
        if not next_token:
            break

    return vpc_ids

def get_vpc_cidrs(vpc_ids, region_name):
    """
    Retrieves a list of CIDR blocks for the provided VPC IDs in the specified region.
    
    Parameters:
        vpc_ids (List[str]): List of VPC IDs to look up.
        region_name (str): AWS region where the VPCs are located.
    
    Returns:
        List[str]: List of VPC CIDR blocks.
    """
    client = boto3.client('ec2', region_name=region_name)
    cidrs = []

    try:
        paginator = client.get_paginator('describe_vpcs')
        page_iterator = paginator.paginate(VpcIds=vpc_ids)

        for page in page_iterator:
            for vpc in page.get('Vpcs', []):
                # Each VPC can have multiple CIDR blocks (IPv4 and IPv6)
                for association in vpc.get('CidrBlockAssociationSet', []):
                    cidr_block = association.get('CidrBlock')
                    if cidr_block:
                        cidrs.append(cidr_block)
    except Exception as error:
        logger.error('<--!! Exception at get_vpc_cidrs: {}'.format(error))
    
    return cidrs

def upload_to_s3(bucket_name, key, data, region):
    """
    Uploads data to an S3 bucket.

    Parameters:
        bucket_name (str): Name of the target S3 bucket.
        key (str): S3 object key (path/filename in bucket).
        data (str | bytes | file-like): The content to upload.
        region (str): AWS region where the bucket is located.

    Returns:
        bool: True if upload succeeds, False otherwise.
    """
    client = boto3.client('s3', region_name=region)

    try:
        client.put_object(Bucket=bucket_name, Key=key, Body=data)
        print(f"Successfully uploaded to s3://{bucket_name}/{key}")
        return True
    except Exception as error:
        logger.error('<--!! Exception at upload_to_s3: {}'.format(error))
        return False

def lambda_handler(event, context):
    region = os.environ['AWS_REGION']
    bucket_name = os.environ['BUCKET_NAME']
    
    logger.info('<-- Searching for core networks in region: {}'.format(region))
    core_network_ids = get_core_network_ids(region)
    for core_network_id in core_network_ids:
        logger.info('<-- Searching for core network: {}'.format(core_network_id))
        segments = get_segments(core_network_id, region)
        for segment in segments:
            logger.info('<-- Searching segment: {}'.format(segment))
            vpcids_for_attachments = get_vpcid_for_vpc_attachments_by_segment(core_network_id, segment, region)
            logger.info('--> Matching VPC IDs: {}'.format(vpcids_for_attachments))
            if not vpcids_for_attachments:
                logger.info('--> No matching VPCs found for segment: {}'.format(segment))
                upload_file = upload_to_s3(bucket_name, f"{core_network_id}-{segment}-segment-vpc-cidrs.txt", "", region)
                continue
            vpc_cidrs = get_vpc_cidrs(vpcids_for_attachments, region)
            logger.info('--> VPC CIDRs: {}'.format(vpc_cidrs))
            upload_file = upload_to_s3(bucket_name, f"{core_network_id}-{segment}-segment-vpc-cidrs.txt", "\n".join(vpc_cidrs), region)
