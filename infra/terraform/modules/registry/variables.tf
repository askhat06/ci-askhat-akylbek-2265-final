variable "prefix" { type = string }
variable "region" { type = string }
variable "labels" { type = map(string) }
variable "reader_members" { type = map(string) }
variable "writer_members" { type = map(string) }
