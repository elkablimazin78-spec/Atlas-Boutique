/* ============================================================================
   01_schemas.sql : schémas de la base AtlasBoutique
   Prérequis : 00_database.sql exécuté.
   Rejouable : oui (création conditionnelle).
   - dbo : les 11 tables (MPD)
   - api : vues et procédures exposées au compte applicatif ; il n'aura AUCUN
           droit direct sur dbo (moindre privilège, voir 08_securite.sql)
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;

IF SCHEMA_ID(N'api') IS NULL
    EXEC (N'CREATE SCHEMA api AUTHORIZATION dbo;');
GO

SELECT s.name AS schema_name, p.name AS proprietaire
FROM sys.schemas AS s
JOIN sys.database_principals AS p ON p.principal_id = s.principal_id
WHERE s.name IN (N'dbo', N'api');
GO
