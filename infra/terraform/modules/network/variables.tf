variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "subnets" {
  description = "Tier name => CIDR (public, app, db)"
  type        = map(string)
}
variable "private_google_access_tiers" {
  type    = set(string)
  default = ["app", "db"]
}
variable "nat_tiers" {
  description = "Only the private tiers get outbound internet through Cloud NAT"
  type        = set(string)
  default     = ["app", "db"]
}
variable "policy_association_name" {
  description = "Name of the policy->VPC association (the console picked it; see imports.tf)"
  type        = string
}
