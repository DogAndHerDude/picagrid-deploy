-- Kratos, Hydra and the API each own a database. Only runs on a fresh volume, so compose.yaml's
-- hydra-database makes Hydra's on servers set up before it.
CREATE DATABASE kratos;
CREATE DATABASE hydra;
