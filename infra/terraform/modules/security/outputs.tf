output "sa_emails" { value = { for k, s in google_service_account.sa : k => s.email } }
output "sa_members" { value = { for k, s in google_service_account.sa : k => s.member } }
output "secret_ids" { value = { for k, s in google_secret_manager_secret.s : k => s.secret_id } }
