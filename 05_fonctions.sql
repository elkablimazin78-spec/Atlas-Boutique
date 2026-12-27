/* ============================================================================
   05_fonctions.sql : 2 fonctions du schéma dbo (étape 7a)
   Prérequis : 02_tables.sql exécuté. Rejouable : oui (CREATE OR ALTER).
   Les triggers (07_triggers.sql) et les procédures (06_procedures.sql) s'appuient sur ces fonctions.

   1) dbo.fn_auteur() : identité à enregistrer dans les colonnes « auteur » (RG-24).
      Retourne le contexte applicatif de la session (SESSION_CONTEXT 'auteur') s'il est
      renseigné, sinon le login SQL (SUSER_SNAME()).
      Justification : le site se connecte avec UN seul compte ; sans contexte applicatif,
      l'auteur de chaque changement serait toujours ce compte et RG-24 n'apprendrait rien.
      L'application appelle sp_set_session_context N'auteur' après authentification.
      Alternatives écartées : (a) un paramètre @auteur dans chaque procédure : oubli
      possible, et les triggers ne le voient pas ; (b) CONTEXT_INFO : binaire de 128 octets,
      ancien mécanisme, sans clé nommée.
      La fonction est scalaire : les triggers l'appellent UNE fois dans une variable, jamais
      ligne par ligne.

   2) dbo.fn_transitions_autorisees() : graphe des statuts de commande (RG-16) sous forme
      de fonction table inline (7 transitions du cahier des charges, section 4.1).
      Justification : une seule source de vérité, utilisée en jointure ensembliste par le
      trigger et par les procédures.
      Alternatives écartées : (a) suite de IF / CASE recopiée à plusieurs endroits : dérive
      possible entre trigger et procédures ; (b) table physique des transitions : une
      12e table, absente du MPD validé au livrable 2.
   ============================================================================ */
USE AtlasBoutique;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

CREATE OR ALTER FUNCTION dbo.fn_auteur ()
RETURNS NVARCHAR(128)
AS
BEGIN
    RETURN COALESCE(CONVERT(NVARCHAR(128), SESSION_CONTEXT(N'auteur')),
                    CONVERT(NVARCHAR(128), SUSER_SNAME()));
END;
GO

CREATE OR ALTER FUNCTION dbo.fn_transitions_autorisees ()
RETURNS TABLE
AS
RETURN
    SELECT t.ancien_statut, t.nouveau_statut
    FROM (VALUES ('EnAttente', 'Payee'),      -- RG-15 : contrôlée par la procédure de changement de statut
                 ('EnAttente', 'Annulee'),    -- RG-12 : remise en stock
                 ('Payee',     'Preparee'),   -- règlement intégral requis
                 ('Payee',     'Annulee'),    -- RG-12 + RG-20
                 ('Preparee',  'Expediee'),   -- RG-17 : au moins une livraison
                 ('Preparee',  'Annulee'),    -- RG-12 + RG-20
                 ('Expediee',  'Livree')      -- RG-10 : dernier colis reçu
         ) AS t (ancien_statut, nouveau_statut);
GO

-- ------------------------------------------------------------ Vérifications
-- 1) Les 2 fonctions existent : 2 lignes attendues
SELECT name AS fonction, type_desc
FROM sys.objects
WHERE name IN (N'fn_auteur', N'fn_transitions_autorisees') AND schema_id = SCHEMA_ID(N'dbo')
ORDER BY name;

-- 2) Sans contexte applicatif : le login SQL de la session
SELECT dbo.fn_auteur() AS auteur_sans_contexte, SUSER_SNAME() AS login_sql;

-- 3) Avec contexte applicatif : la valeur posée par l'application
EXEC sys.sp_set_session_context @key = N'auteur', @value = N'service_client_demo';
SELECT dbo.fn_auteur() AS auteur_avec_contexte;
EXEC sys.sp_set_session_context @key = N'auteur', @value = NULL;

-- 4) Le graphe compte 7 transitions ; Expediee -> Annulee et Livree -> Payee en sont absentes
SELECT COUNT(*) AS nb_transitions,
       SUM(CASE WHEN ancien_statut = 'Expediee' AND nouveau_statut = 'Annulee' THEN 1 ELSE 0 END) AS expediee_vers_annulee,
       SUM(CASE WHEN ancien_statut = 'Livree' THEN 1 ELSE 0 END) AS depuis_livree
FROM dbo.fn_transitions_autorisees();
GO
