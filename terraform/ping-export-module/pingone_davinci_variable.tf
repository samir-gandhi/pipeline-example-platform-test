
resource "pingone_davinci_variable" "pingcli__temp-var_company" {
  environment_id = var.pingone_environment_id
  name           = "temp-var"
  context        = "company"
  data_type      = "string"
  mutable        = true
  min            = 0
  max            = 2000

  value = {
    string = var.davinci_variable_temp_var_value
  }
}