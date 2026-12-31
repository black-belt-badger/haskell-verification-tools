variable "defer_seller_value" {
  type = bool
}

resource "terraform_data" "seller" {
  input = "HEKATE_SYNTHETIC_TERRAFORM_VALUE"
}

resource "terraform_data" "buyer" {
  input = var.defer_seller_value ? terraform_data.seller.output : terraform_data.seller.input
}

resource "terraform_data" "worker" {
  input = terraform_data.seller.input
}

resource "terraform_data" "audit" {
  depends_on = [terraform_data.seller]
}

resource "terraform_data" "fixture_control" {
  input = sensitive("TERRAFORM_PRIVATE_SENTINEL")
}

resource "terraform_data" "test_double" {
  for_each = toset(["TERRAFORM_PRIVATE_INSTANCE_KEY"])
  input    = terraform_data.worker.output
}
