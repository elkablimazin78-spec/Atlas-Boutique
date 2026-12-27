/* ============================================================================
   T02_vues.sql : vérifie les 5 vues sur un mini jeu de données
   Prérequis : 02_tables.sql, 03_index.sql et 04_vues.sql exécutés.
   Principe : les données de test sont créées dans une transaction annulée à la
   fin ; les résultats sont gardés dans une variable de type table (non annulée).
   Les contrôles ne filtrent que sur les lignes du test : ils restent valables
   même quand le jeu de données volumineux est chargé.
   Règles couvertes : RG-04, RG-15, RG-19, RG-21 (stock en alerte), CA, délais.
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;

DECLARE @R TABLE (id INT IDENTITY(1,1), vue VARCHAR(40), test NVARCHAR(120), attendu VARCHAR(60), obtenu VARCHAR(80), verdict VARCHAR(6));
DECLARE @c INT, @a INT, @cat INT, @p1 INT, @p2 INT, @p3 INT, @cmd BIGINT, @cmdAnnul BIGINT;
DECLARE @v1 DECIMAL(12,2), @v2 DECIMAL(12,2), @v3 DECIMAL(12,2), @v4 DECIMAL(12,2), @d DECIMAL(10,2), @k INT;

BEGIN TRAN;

-- ---------------------------------------------------------------- données
INSERT dbo.Client (email, nom, prenom) VALUES (N't02.client@example.ma', N'Test', N'Vues');
SET @c = SCOPE_IDENTITY();
INSERT dbo.Adresse (client_id, ligne1, code_postal, ville, pays, est_defaut) VALUES (@c, N'1 rue du Test', '10000', N'Rabat', N'Maroc', 1);
SET @a = SCOPE_IDENTITY();

INSERT dbo.Categorie (code, libelle, est_actif) VALUES ('T02-ACTIVE', N'Catégorie test active', 1);
SET @cat = SCOPE_IDENTITY();

INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte, est_actif)
VALUES (@cat, 'T02-CARNET', N'Carnet test', 10.03, 20.00, 100, 10, 1);       -- visible, stock suffisant
SET @p1 = SCOPE_IDENTITY();
INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte, est_actif)
VALUES (@cat, 'T02-RETIRE', N'Produit retiré', 5, 20, 3, 10, 0);             -- retiré de la vente
SET @p2 = SCOPE_IDENTITY();
INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte, est_actif)
VALUES (@cat, 'T02-RARE', N'Produit en alerte', 20, 20, 5, 10, 1);          -- stock 5 < seuil 10
SET @p3 = SCOPE_IDENTITY();

-- commande de référence : 3 x 10,03 HT (20 %) = 36,11 TTC ; encaissé 10,00 ; un paiement refusé ignoré
INSERT dbo.Commande (client_id, adresse_livraison_id, adresse_facturation_id, numero_commande, snap_liv_ligne1, snap_liv_code_postal, snap_liv_ville, snap_liv_pays, snap_fact_ligne1, snap_fact_code_postal, snap_fact_ville, snap_fact_pays)
VALUES (@c, @a, @a, 'T02-CMD-001', N'1 rue du Test', '10000', N'Rabat', N'Maroc', N'1 rue du Test', '10000', N'Rabat', N'Maroc');
SET @cmd = SCOPE_IDENTITY();
INSERT dbo.LigneCommande (commande_id, produit_id, quantite, prix_unitaire_ht, taux_tva) VALUES (@cmd, @p1, 3, 10.03, 20.00);
INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp, reference_transaction, montant) VALUES (@cmd, 'Encaissement', 'Valide', 'PSP_T02', N'T02-TX-1', 10.00);
INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp, reference_transaction, montant) VALUES (@cmd, 'Encaissement', 'Refuse', 'PSP_T02', N'T02-TX-2', 99.00);
INSERT dbo.Livraison (commande_id, transporteur, numero_suivi, statut_livraison, date_expedition, date_reception)
VALUES (@cmd, 'T02_TRANSPORT', 'T02-SUIVI-1', 'Recue', SYSUTCDATETIME(), DATEADD(DAY, 2, SYSUTCDATETIME()));

-- commande annulée : ne doit pas compter dans le chiffre d'affaires
INSERT dbo.Commande (client_id, adresse_livraison_id, adresse_facturation_id, numero_commande, statut_commande, snap_liv_ligne1, snap_liv_code_postal, snap_liv_ville, snap_liv_pays, snap_fact_ligne1, snap_fact_code_postal, snap_fact_ville, snap_fact_pays)
VALUES (@c, @a, @a, 'T02-CMD-002', 'Annulee', N'1 rue du Test', '10000', N'Rabat', N'Maroc', N'1 rue du Test', '10000', N'Rabat', N'Maroc');
SET @cmdAnnul = SCOPE_IDENTITY();
INSERT dbo.LigneCommande (commande_id, produit_id, quantite, prix_unitaire_ht, taux_tva) VALUES (@cmdAnnul, @p1, 100, 10.03, 20.00);

-- ---------------------------------------------------------------- v_catalogue_actif
SELECT @k = COUNT(*) FROM api.v_catalogue_actif WHERE sku = 'T02-CARNET';
INSERT @R VALUES ('v_catalogue_actif', N'produit actif visible', '1 ligne', CONCAT(@k, ' ligne(s)'), IIF(@k = 1, 'OK', 'ÉCHEC'));
SELECT @k = COUNT(*) FROM api.v_catalogue_actif WHERE sku = 'T02-RETIRE';
INSERT @R VALUES ('v_catalogue_actif', N'produit retiré de la vente masqué (RG-04)', '0 ligne', CONCAT(@k, ' ligne(s)'), IIF(@k = 0, 'OK', 'ÉCHEC'));
SELECT @v1 = prix_ttc_actuel FROM api.v_catalogue_actif WHERE sku = 'T02-CARNET';
INSERT @R VALUES ('v_catalogue_actif', N'prix TTC = 10,03 x 1,20 arrondi', '12.04', CONVERT(VARCHAR(30), @v1), IIF(@v1 = 12.04, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- v_commande_solde
SELECT @v1 = total_ttc, @v2 = encaisse_net, @v3 = reste_a_payer FROM api.v_commande_solde WHERE numero_commande = 'T02-CMD-001';
INSERT @R VALUES ('v_commande_solde', N'total TTC de la commande', '36.11', CONVERT(VARCHAR(30), @v1), IIF(@v1 = 36.11, 'OK', 'ÉCHEC'));
INSERT @R VALUES ('v_commande_solde', N'encaissé net : le paiement refusé est ignoré', '10.00', CONVERT(VARCHAR(30), @v2), IIF(@v2 = 10.00, 'OK', 'ÉCHEC'));
INSERT @R VALUES ('v_commande_solde', N'reste à payer (scénario témoin)', '26.11', CONVERT(VARCHAR(30), @v3), IIF(@v3 = 26.11, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- v_stock_alerte
SELECT @k = COUNT(*) FROM api.v_stock_alerte WHERE sku = 'T02-RARE';
INSERT @R VALUES ('v_stock_alerte', N'stock 5 < seuil 10 : produit listé', '1 ligne', CONCAT(@k, ' ligne(s)'), IIF(@k = 1, 'OK', 'ÉCHEC'));
SELECT @k = COUNT(*) FROM api.v_stock_alerte WHERE sku IN ('T02-CARNET', 'T02-RETIRE');
INSERT @R VALUES ('v_stock_alerte', N'stock suffisant ou produit retiré : non listé', '0 ligne', CONCAT(@k, ' ligne(s)'), IIF(@k = 0, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- v_ventes_mensuelles_categorie
SELECT @v1 = SUM(ca_ttc), @v2 = SUM(ca_ht), @k = SUM(nb_commandes)
FROM api.v_ventes_mensuelles_categorie WHERE categorie_code = 'T02-ACTIVE';
INSERT @R VALUES ('v_ventes_mensuelles', N'CA TTC hors commande annulée', '36.11', CONVERT(VARCHAR(30), @v1), IIF(@v1 = 36.11, 'OK', 'ÉCHEC'));
INSERT @R VALUES ('v_ventes_mensuelles', N'CA HT hors commande annulée', '30.09', CONVERT(VARCHAR(30), @v2), IIF(@v2 = 30.09, 'OK', 'ÉCHEC'));
INSERT @R VALUES ('v_ventes_mensuelles', N'une seule commande comptée', '1', CONVERT(VARCHAR(30), @k), IIF(@k = 1, 'OK', 'ÉCHEC'));

-- ---------------------------------------------------------------- v_delai_livraison_transporteur
SELECT @d = delai_moyen_jours, @k = nb_colis_recus FROM api.v_delai_livraison_transporteur WHERE transporteur = 'T02_TRANSPORT';
INSERT @R VALUES ('v_delai_livraison', N'1 colis reçu', '1', CONVERT(VARCHAR(30), @k), IIF(@k = 1, 'OK', 'ÉCHEC'));
INSERT @R VALUES ('v_delai_livraison', N'délai moyen d''environ 2 jours', 'entre 1.99 et 2.01', CONVERT(VARCHAR(30), @d), IIF(@d BETWEEN 1.99 AND 2.01, 'OK', 'ÉCHEC'));

ROLLBACK TRAN;   -- la base reste vide

SELECT id, vue, test, attendu, obtenu, verdict FROM @R ORDER BY id;
SELECT COUNT(*) AS nb_tests,
       SUM(IIF(verdict = 'OK', 1, 0)) AS nb_ok,
       SUM(IIF(verdict = 'OK', 0, 1)) AS nb_echecs
FROM @R;
GO
