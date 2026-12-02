locals {
  kb_embedding_model_id = "amazon.titan-embed-text-v2:0"
  kb_embedding_dim      = 1024
  kb_embedding_arn      = "arn:aws:bedrock:${var.region}::foundation-model/${local.kb_embedding_model_id}"
  kb_name               = "growpath-prod-plant-care"
  kb_source_arn         = "arn:aws:bedrock:${var.region}:${data.aws_caller_identity.current.account_id}:knowledge-base/*"
}

module "s3_kb_docs" {
  source  = "terraform-aws-modules/s3-bucket/aws"
  version = "~> 5.18"

  bucket        = "growpath-prod-kb-docs-${local.bucket_suffix}"
  force_destroy = true

  control_object_ownership = true
  object_ownership         = "BucketOwnerEnforced"

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true

  attach_deny_insecure_transport_policy = true

  server_side_encryption_configuration = {
    rule = {
      apply_server_side_encryption_by_default = {
        sse_algorithm = "AES256"
      }
      bucket_key_enabled = true
    }
  }

  lifecycle_rule = [{
    id      = "abort-multipart"
    enabled = true
    filter  = {}

    abort_incomplete_multipart_upload_days = 7
  }]
}

resource "aws_s3vectors_index" "kb" {
  vector_bucket_name = aws_s3vectors_vector_bucket.kb.vector_bucket_name
  index_name         = "plant-care"
  data_type          = "float32"
  dimension          = local.kb_embedding_dim
  distance_metric    = "cosine"

  # Bedrock stores the chunk text and its metadata next to the vector; they must not count against the filterable limit.
  metadata_configuration {
    non_filterable_metadata_keys = ["AMAZON_BEDROCK_TEXT", "AMAZON_BEDROCK_METADATA"]
  }
}

module "kb_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role"
  version = "~> 6.11"

  name            = "${var.cluster_name}-bedrock-kb"
  use_name_prefix = false

  trust_policy_permissions = {
    Bedrock = {
      actions    = ["sts:AssumeRole"]
      principals = [{ type = "Service", identifiers = ["bedrock.amazonaws.com"] }]
      condition = [
        {
          test     = "StringEquals"
          variable = "aws:SourceAccount"
          values   = [data.aws_caller_identity.current.account_id]
        },
        {
          test     = "ArnLike"
          variable = "aws:SourceArn"
          values   = [local.kb_source_arn]
        },
      ]
    }
  }

  create_inline_policy = true
  inline_policy_permissions = {
    Embed = {
      actions   = ["bedrock:InvokeModel"]
      resources = [local.kb_embedding_arn]
    }
    ReadDocuments = {
      actions   = ["s3:ListBucket", "s3:GetObject"]
      resources = [module.s3_kb_docs.s3_bucket_arn, "${module.s3_kb_docs.s3_bucket_arn}/*"]
    }
    Vectors = {
      actions = [
        "s3vectors:GetIndex",
        "s3vectors:QueryVectors",
        "s3vectors:PutVectors",
        "s3vectors:GetVectors",
        "s3vectors:ListVectors",
        "s3vectors:DeleteVectors",
      ]
      resources = [aws_s3vectors_index.kb.index_arn]
    }
  }
}

resource "aws_bedrockagent_knowledge_base" "plant_care" {
  name     = local.kb_name
  role_arn = module.kb_role.arn

  knowledge_base_configuration {
    type = "VECTOR"

    vector_knowledge_base_configuration {
      embedding_model_arn = local.kb_embedding_arn

      embedding_model_configuration {
        bedrock_embedding_model_configuration {
          dimensions          = local.kb_embedding_dim
          embedding_data_type = "FLOAT32"
        }
      }
    }
  }

  storage_configuration {
    type = "S3_VECTORS"

    s3_vectors_configuration {
      index_arn = aws_s3vectors_index.kb.index_arn
    }
  }
}

resource "aws_bedrockagent_data_source" "docs" {
  knowledge_base_id = aws_bedrockagent_knowledge_base.plant_care.id
  name              = "plant-care-docs"

  data_source_configuration {
    type = "S3"

    s3_configuration {
      bucket_arn = module.s3_kb_docs.s3_bucket_arn
    }
  }

  vector_ingestion_configuration {
    chunking_configuration {
      chunking_strategy = "FIXED_SIZE"

      fixed_size_chunking_configuration {
        max_tokens         = 300
        overlap_percentage = 20
      }
    }
  }
}
