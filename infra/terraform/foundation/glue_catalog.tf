resource "aws_glue_catalog_database" "this" {
  for_each     = local.layers
  name         = local.database[each.key]
  description  = "Olist ${each.key} layer (Iceberg tables)."
  location_uri = "s3://${local.bucket["lake"]}/${each.key}/"
}
