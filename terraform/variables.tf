variable "region" {
  default = "us-east-1"
}

variable "project" {
  default = "nba-scraper"
}

variable "db_username" {
  default = "nba"
}

variable "db_password" {
  description = "Postgres master password (pass via TF_VAR_db_password or tfvars; never commit)"
  type        = string
  sensitive   = true
}

variable "db_name" {
  default = "nba"
}

# How often the scraper runs. Default: weekly, Monday 6am UTC.
variable "schedule_expression" {
  default = "cron(0 6 ? * MON *)"
}

variable "start_year" {
  default = "2010"
}

variable "end_year" {
  default = "2019"
}
