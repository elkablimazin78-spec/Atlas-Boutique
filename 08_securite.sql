/* ============================================================================
   08_securite.sql : sécurité de la base (étape 10)
   Prérequis : scripts 02 à 07 et 06b exécutés (objets api, triggers, séquence). Rejouable : oui.
   Exigences H-04 : au moins 4 rôles ; aucun droit direct sur les tables pour le compte applicatif (accès
   exclusif par vues et procédures) ; au moins une mesure avancée ; aucun mot de passe réel dans le dépôt.
   Contenu : 6 rôles (un par acteur du cahier des charges), 6 utilisateurs de test sans login, GRANT, DENY
   sur les historiques (RG-25) et sur les suppressions (RG-04), masquage dynamique des données personnelles.

   CHOIX DE CONCEPTION (justification / alternative écartée)
   1) Un rôle par acteur : r_application (site), r_catalogue, r_logistique, r_service_client, r_compta,
      r_direction. Les droits sont accordés aux rôles, jamais aux personnes. Alternative écartée : un rôle
      applicatif unique ou db_datareader / db_datawriter : bien trop larges, ils donnent accès à toutes les
      tables.
   2) Le site (r_application) n'a QUE : EXECUTE sur 2 procédures (+ le type de panier et la séquence des
      numéros) et SELECT sur la vue du catalogue. Les procédures lisent et écrivent les tables par
      chaînage de propriété (même propriétaire dbo) : aucun droit sur les tables n'est nécessaire.
      Le catalogue n'a des droits que sur des COLONNES : le stock ne se modifie jamais directement (RG-06).
   3) DENY adressé à public (donc à tous, sauf dbo et sysadmin) :
      - UPDATE et DELETE sur les 4 tables d'historique : HistoriquePrixProduit, HistoriqueStatutCommande,
        MouvementStock, Paiement (RG-25) ;
      - DELETE sur Produit, Client, Commande, LigneCommande, Livraison : retrait logique, pas de
        suppression physique (RG-04, statuts client, archive des commandes).
      Un DENY l'emporte sur tout GRANT ultérieur accordé par erreur. Les procédures et les triggers, qui
      accèdent aux tables par chaînage de propriété, ne sont pas touchés. Alternatives écartées : se
      contenter de ne rien accorder (un GRANT accidentel suffirait à ouvrir la brèche) ; triggers INSTEAD OF
      DELETE (plus lourds et contournables).
   4) Aucun mot de passe dans le dépôt : les 6 utilisateurs sont créés SANS LOGIN (ils servent aux tests par
      EXECUTE AS USER). Au déploiement, le login du site est créé avec un mot de passe tiré du coffre de
      secrets, puis rattaché à l'utilisateur :
          sqlcmd ... -v APP_PASSWORD="<valeur du coffre>"
          CREATE LOGIN app_atlas WITH PASSWORD = '$(APP_PASSWORD)', CHECK_POLICY = ON;
          ALTER USER u_site_web WITH LOGIN = app_atlas;
      Alternative écartée : mot de passe écrit dans un script versionné (interdit par H-04).
   5) Mesure avancée : masquage dynamique (Dynamic Data Masking) de client.email (fonction email()) et
      client.telephone (partial). Seul r_service_client reçoit UNMASK, accordé colonne par colonne (SQL Server
      2022 et suivants, l'instance est en version 17.0). Limite assumée : le masquage n'est pas un chiffrement
      (un utilisateur qui peut filtrer sur la colonne peut deviner une valeur) ; il est donc combiné au
      refus de lecture de la table Client pour tous les autres rôles. Alternatives écartées : sécurité par
      ligne (les accès passent par des procédures qui verrouillent les lignes : un prédicat de plus
      compliquerait le verrouillage et les tests) ; Always Encrypted (incompatible avec les contraintes
      LIKE et la recherche par e-mail du service client).
   ============================================================================ */
USE AtlasBoutique;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ------------------------------------------------------------ 1) rôles
IF DATABASE_PRINCIPAL_ID(N'r_application')    IS NULL CREATE ROLE r_application;
IF DATABASE_PRINCIPAL_ID(N'r_catalogue')      IS NULL CREATE ROLE r_catalogue;
IF DATABASE_PRINCIPAL_ID(N'r_logistique')     IS NULL CREATE ROLE r_logistique;
IF DATABASE_PRINCIPAL_ID(N'r_service_client') IS NULL CREATE ROLE r_service_client;
IF DATABASE_PRINCIPAL_ID(N'r_compta')         IS NULL CREATE ROLE r_compta;
IF DATABASE_PRINCIPAL_ID(N'r_direction')      IS NULL CREATE ROLE r_direction;
GO

-- ------------------------------------------------------------ 2) utilisateurs de test (sans login, sans mot de passe)
IF DATABASE_PRINCIPAL_ID(N'u_site_web')       IS NULL CREATE USER u_site_web       WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID(N'u_catalogue')      IS NULL CREATE USER u_catalogue      WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID(N'u_logistique')     IS NULL CREATE USER u_logistique     WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID(N'u_service_client') IS NULL CREATE USER u_service_client WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID(N'u_compta')         IS NULL CREATE USER u_compta         WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID(N'u_direction')      IS NULL CREATE USER u_direction      WITHOUT LOGIN;
ALTER ROLE r_application    ADD MEMBER u_site_web;
ALTER ROLE r_catalogue      ADD MEMBER u_catalogue;
ALTER ROLE r_logistique     ADD MEMBER u_logistique;
ALTER ROLE r_service_client ADD MEMBER u_service_client;
ALTER ROLE r_compta         ADD MEMBER u_compta;
ALTER ROLE r_direction      ADD MEMBER u_direction;
GO

-- ------------------------------------------------------------ 3) droits accordés
-- Site web : procédures et vue du catalogue uniquement
GRANT SELECT  ON api.v_catalogue_actif          TO r_application;
GRANT EXECUTE ON api.usp_creer_commande         TO r_application;
GRANT EXECUTE ON api.usp_enregistrer_paiement   TO r_application;
GRANT EXECUTE ON TYPE::api.type_ligne_panier    TO r_application;
GRANT UPDATE  ON OBJECT::dbo.seq_numero_commande TO r_application;     -- NEXT VALUE FOR : numéro de commande

-- Gestionnaire du catalogue : droits par colonnes (jamais stock_disponible, jamais de suppression)
GRANT SELECT ON dbo.Produit   TO r_catalogue;
GRANT SELECT ON dbo.Categorie TO r_catalogue;
GRANT INSERT ON dbo.Produit   (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, seuil_alerte, est_actif) TO r_catalogue;
GRANT UPDATE ON dbo.Produit   (categorie_id, designation, prix_ht_actuel, taux_tva_actuel, seuil_alerte, est_actif)      TO r_catalogue;
GRANT INSERT ON dbo.Categorie (parent_categorie_id, code, libelle, est_actif) TO r_catalogue;
GRANT UPDATE ON dbo.Categorie (parent_categorie_id, libelle, est_actif)       TO r_catalogue;
GRANT SELECT ON api.v_catalogue_actif TO r_catalogue;
GRANT SELECT ON api.v_stock_alerte    TO r_catalogue;

-- Logistique : procédures de livraison, de statut et de réapprovisionnement
GRANT EXECUTE ON api.usp_enregistrer_livraison TO r_logistique;
GRANT EXECUTE ON api.usp_confirmer_reception   TO r_logistique;
GRANT EXECUTE ON api.usp_reapprovisionner      TO r_logistique;
GRANT EXECUTE ON api.usp_changer_statut        TO r_logistique;
GRANT SELECT  ON api.v_stock_alerte            TO r_logistique;
GRANT SELECT  ON api.v_commande_solde          TO r_logistique;
GRANT SELECT  ON api.v_delai_livraison_transporteur TO r_logistique;

-- Service client : annulation et remboursements ; lecture des clients (e-mail et téléphone en clair) et des commandes
GRANT EXECUTE ON api.usp_annuler_commande            TO r_service_client;
GRANT EXECUTE ON api.usp_enregistrer_remboursement   TO r_service_client;
GRANT EXECUTE ON api.usp_confirmer_remboursement     TO r_service_client;
GRANT SELECT  ON dbo.Client   TO r_service_client;
GRANT SELECT  ON dbo.Commande TO r_service_client;
GRANT SELECT  ON api.v_commande_solde TO r_service_client;
GRANT UNMASK  ON dbo.Client (email)     TO r_service_client;
GRANT UNMASK  ON dbo.Client (telephone) TO r_service_client;

-- Comptabilité : paiements et lignes (TVA), vues de rapprochement ; aucune donnée client
GRANT SELECT ON dbo.Paiement       TO r_compta;
GRANT SELECT ON dbo.LigneCommande  TO r_compta;
GRANT SELECT ON api.v_commande_solde TO r_compta;
GRANT SELECT ON api.v_ventes_mensuelles_categorie TO r_compta;

-- Direction : tableaux de bord par les vues du schéma api uniquement
GRANT SELECT ON SCHEMA::api TO r_direction;
GO

-- ------------------------------------------------------------ 4) DENY : historiques non modifiables (RG-25), pas de suppression physique (RG-04)
DENY UPDATE, DELETE ON dbo.HistoriquePrixProduit      TO public;
DENY UPDATE, DELETE ON dbo.HistoriqueStatutCommande   TO public;
DENY UPDATE, DELETE ON dbo.MouvementStock             TO public;
DENY UPDATE, DELETE ON dbo.Paiement                   TO public;
DENY DELETE ON dbo.Produit        TO public;
DENY DELETE ON dbo.Client         TO public;
DENY DELETE ON dbo.Commande       TO public;
DENY DELETE ON dbo.LigneCommande  TO public;
DENY DELETE ON dbo.Livraison      TO public;
GO

-- ------------------------------------------------------------ 5) masquage dynamique des données personnelles
IF NOT EXISTS (SELECT 1 FROM sys.masked_columns WHERE object_id = OBJECT_ID(N'dbo.Client') AND name = N'email' AND is_masked = 1)
BEGIN TRY
    ALTER TABLE dbo.Client ALTER COLUMN email ADD MASKED WITH (FUNCTION = 'email()');
END TRY
BEGIN CATCH
    -- la colonne est utilisée par des contraintes : on les retire, on masque, puis on les recrée à l'identique (02_tables.sql)
    ALTER TABLE dbo.Client DROP CONSTRAINT CK_Client_email_format;
    ALTER TABLE dbo.Client DROP CONSTRAINT UQ_Client_email;
    ALTER TABLE dbo.Client ALTER COLUMN email ADD MASKED WITH (FUNCTION = 'email()');
    ALTER TABLE dbo.Client ADD CONSTRAINT UQ_Client_email UNIQUE (email) ON FG_REF;
    ALTER TABLE dbo.Client ADD CONSTRAINT CK_Client_email_format CHECK (email LIKE '%_@_%._%' AND email NOT LIKE '% %');
END CATCH;
GO
IF NOT EXISTS (SELECT 1 FROM sys.masked_columns WHERE object_id = OBJECT_ID(N'dbo.Client') AND name = N'telephone' AND is_masked = 1)
    ALTER TABLE dbo.Client ALTER COLUMN telephone ADD MASKED WITH (FUNCTION = 'partial(0,"XXXXXX",3)');
GO

-- ------------------------------------------------------------ Vérifications
-- 1) rôles et membres : 6 lignes attendues
SELECT r.name AS role_name, m.name AS membre
FROM sys.database_role_members AS rm
JOIN sys.database_principals AS r ON r.principal_id = rm.role_principal_id
JOIN sys.database_principals AS m ON m.principal_id = rm.member_principal_id
WHERE r.name LIKE N'r[_]%'
ORDER BY r.name;

-- 2) H-04 : aucun droit accordé directement sur une table au rôle applicatif : attendu 0
SELECT COUNT(*) AS droits_directs_sur_tables_pour_r_application
FROM sys.database_permissions AS p
JOIN sys.objects AS o ON o.object_id = p.major_id
WHERE p.class = 1 AND o.type = 'U' AND p.state IN ('G', 'W')
  AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'r_application');

-- 3) colonnes masquées : 2 lignes attendues (email, telephone)
SELECT OBJECT_NAME(object_id) AS table_name, name AS colonne, masking_function
FROM sys.masked_columns WHERE is_masked = 1;

-- 4) DENY posés : 13 lignes attendues (UPDATE et DELETE sur 4 historiques, soit 8, plus DELETE sur 5 tables)
SELECT OBJECT_NAME(p.major_id) AS table_name, p.permission_name, p.state_desc, USER_NAME(p.grantee_principal_id) AS beneficiaire
FROM sys.database_permissions AS p
WHERE p.class = 1 AND p.state = 'D' AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'public')
  AND OBJECT_NAME(p.major_id) IN (N'HistoriquePrixProduit', N'HistoriqueStatutCommande', N'MouvementStock', N'Paiement',
                                  N'Produit', N'Client', N'Commande', N'LigneCommande', N'Livraison')
ORDER BY table_name, p.permission_name;
GO
