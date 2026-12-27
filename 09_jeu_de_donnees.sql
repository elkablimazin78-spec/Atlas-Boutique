/* ============================================================================
   09_jeu_de_donnees.sql : jeu de données Atlas Boutique à la volumétrie cible
   Prérequis : 02_tables.sql (03_index.sql et 04_vues.sql recommandés avant).
   Rejouable : oui. Les données existantes sont SUPPRIMÉES puis régénérées
   (les valeurs aléatoires changent à chaque exécution, la distribution reste la même).
   À exécuter AVANT 07_triggers.sql ; sinon désactiver les triggers pendant le chargement.
   Les tables temporaires à colonnes texte sont déclarées COLLATE DATABASE_DEFAULT : sans cela, la
   collation de tempdb (SQL_Latin1_General_CP1_CI_AS) entre en conflit avec celle de la base
   (Latin1_General_100_CI_AS), erreur 468.
   Durée : quelques minutes. Espace disque : prévoir environ 2 Go libres.

   VOLUMÉTRIE (sujet, tableau 6.2) : 10 000 clients, 2 000 produits, 30 catégories,
   100 000 commandes, plus de 300 000 lignes de commande, sur 2 ans glissants.

   DISTRIBUTION NON UNIFORME (documentée pour le livrable 5) :
   - ventes par produit : loi de puissance (rang = 1 + 1900 x u^3). Quelques produits
     concentrent une grande part des ventes ; les produits de rang 1901 à 2000
     (5 %) ne sont jamais vendus ;
   - clients : 12 % n'ont jamais commandé ; parmi les autres, quelques gros clients
     (rang = M x u^1,5) ; environ 35 % cessent de commander il y a plus de 6 mois ;
     les comptes suspendus ou inactifs ont tous cessé de commander ;
   - commandes : volume croissant dans le temps (jour = u^0,85), heures 8 h à 23 h ;
   - statuts selon l'âge de la commande : les anciennes sont livrées (88 %) ou
     annulées (12 %), les récentes sont en attente, payées ou préparées ;
   - prix : loi de puissance de 5 à 500 MAD HT ; TVA 20 % (80 %), 10 % (15 %), 7 % (5 %) ;
     30 % des produits ont changé de prix une fois (historique RG-11) ; le prix figé
     dans chaque ligne est celui en vigueur à la date de la commande (RG-05) ;
   - paiements : 12 % réglés en deux versements, 10 % précédés d'un refus, annulations
     après paiement remboursées (80 %) ou en attente de confirmation (RG-20) ;
   - livraisons : 4 transporteurs aux délais différents, 15 % de commandes en 2 colis ;
   - stock : stock_disponible = somme des mouvements (invariant vérifié en fin de
     script) ; 8 % des produits actifs sont sous leur seuil d'alerte (RG-21).
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET XACT_ABORT ON;

-- Les tables temporaires sont supprimées dans un lot à part, avant le lot principal
DROP TABLE IF EXISTS #N, #cat, #leaf, #p0, #prod, #fn, #ln, #city, #street, #c0, #cli, #a0, #addrk,
                     #elig, #o0, #o1, #ord, #l0, #l1, #tot, #liv, #pay, #hist, #dem, #chk;
GO

DECLARE @nCli INT = 10000, @nProd INT = 2000, @nOrd INT = 100000;
DECLARE @now     DATETIME2(3) = SYSUTCDATETIME();
DECLARE @now_end DATETIME2(3) = DATEADD(HOUR, -3, @now);
DECLARE @t0      DATETIME2(3) = DATEADD(DAY, -730, @now_end);   -- jour 0 = il y a 2 ans
DECLARE @M INT, @nLines INT, @sql NVARCHAR(MAX) = N'';

-- ============================================================ 0. Nettoyage
RAISERROR(N'[0/10] Nettoyage des données existantes...', 0, 1) WITH NOWAIT;
DELETE FROM dbo.MouvementStock;
DELETE FROM dbo.Paiement;
DELETE FROM dbo.Livraison;
DELETE FROM dbo.HistoriqueStatutCommande;
DELETE FROM dbo.LigneCommande;
DELETE FROM dbo.Commande;
DELETE FROM dbo.HistoriquePrixProduit;
DELETE FROM dbo.Produit;
DELETE FROM dbo.Categorie;
DELETE FROM dbo.Adresse;
DELETE FROM dbo.Client;

-- Les identifiants repartent de 1 (seulement pour les tables déjà utilisées)
SELECT @sql += N'DBCC CHECKIDENT (N''dbo.' + t.name + N''', RESEED, 0) WITH NO_INFOMSGS;' + CHAR(10)
FROM sys.tables AS t
JOIN sys.identity_columns AS ic ON ic.object_id = t.object_id
WHERE t.schema_id = SCHEMA_ID(N'dbo') AND ic.last_value IS NOT NULL;
EXEC (@sql);

-- Table de nombres 1..400 000
SELECT TOP (400000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n
INTO #N
FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b;
CREATE UNIQUE CLUSTERED INDEX ix_N ON #N (n);

-- ============================================================ 1. Catégories (30, 3 niveaux)
RAISERROR(N'[1/10] Catégories...', 0, 1) WITH NOWAIT;
CREATE TABLE #cat (code VARCHAR(30) COLLATE DATABASE_DEFAULT PRIMARY KEY, parent_code VARCHAR(30) COLLATE DATABASE_DEFAULT NULL, libelle NVARCHAR(100) COLLATE DATABASE_DEFAULT NOT NULL, lvl TINYINT NOT NULL);
INSERT #cat (code, parent_code, libelle, lvl) VALUES
 ('BUREAU',  NULL, N'Articles de bureau', 1), ('MAISON', NULL, N'Maison', 1), ('VOYAGE', NULL, N'Voyage', 1),
 ('LOISIRS', NULL, N'Loisirs', 1), ('CUISINE', NULL, N'Cuisine', 1),
 ('BUR-PAPETERIE', 'BUREAU', N'Papeterie', 2), ('BUR-ECRITURE', 'BUREAU', N'Écriture', 2), ('BUR-RANGEMENT', 'BUREAU', N'Rangement et classement', 2),
 ('MAI-DECO', 'MAISON', N'Décoration', 2), ('MAI-ENTRETIEN', 'MAISON', N'Entretien', 2), ('MAI-LUMINAIRES', 'MAISON', N'Luminaires', 2),
 ('VOY-BAGAGES', 'VOYAGE', N'Bagages', 2), ('VOY-ACCESSOIRES', 'VOYAGE', N'Accessoires de voyage', 2), ('VOY-SACS', 'VOYAGE', N'Sacs à dos', 2),
 ('LOI-JEUX', 'LOISIRS', N'Jeux et jouets', 2), ('LOI-SPORT', 'LOISIRS', N'Sport et plein air', 2), ('LOI-CREATIF', 'LOISIRS', N'Loisirs créatifs', 2),
 ('CUI-USTENSILES', 'CUISINE', N'Ustensiles', 2), ('CUI-VAISSELLE', 'CUISINE', N'Vaisselle', 2), ('CUI-PETIT-ELEC', 'CUISINE', N'Petit électroménager', 2),
 ('BUR-CARNETS', 'BUR-PAPETERIE', N'Carnets et cahiers', 3), ('BUR-AGENDAS', 'BUR-PAPETERIE', N'Agendas et planners', 3),
 ('BUR-STYLOS', 'BUR-ECRITURE', N'Stylos', 3), ('BUR-MARQUEURS', 'BUR-ECRITURE', N'Marqueurs et surligneurs', 3),
 ('VOY-VALISES', 'VOY-BAGAGES', N'Valises rigides', 3), ('VOY-CABINE', 'VOY-BAGAGES', N'Valises cabine', 3),
 ('LOI-PUZZLES', 'LOI-JEUX', N'Puzzles', 3), ('LOI-SOCIETE', 'LOI-JEUX', N'Jeux de société', 3),
 ('CUI-COUTEAUX', 'CUI-USTENSILES', N'Couteaux', 3), ('CUI-CASSEROLES', 'CUI-USTENSILES', N'Casseroles et poêles', 3);

INSERT dbo.Categorie (parent_categorie_id, code, libelle)
SELECT p.categorie_id, c.code, c.libelle FROM #cat AS c LEFT JOIN dbo.Categorie AS p ON p.code = c.parent_code WHERE c.lvl = 1 ORDER BY c.code;
INSERT dbo.Categorie (parent_categorie_id, code, libelle)
SELECT p.categorie_id, c.code, c.libelle FROM #cat AS c JOIN dbo.Categorie AS p ON p.code = c.parent_code WHERE c.lvl = 2 ORDER BY c.code;
INSERT dbo.Categorie (parent_categorie_id, code, libelle)
SELECT p.categorie_id, c.code, c.libelle FROM #cat AS c JOIN dbo.Categorie AS p ON p.code = c.parent_code WHERE c.lvl = 3 ORDER BY c.code;

-- Les produits sont rattachés aux catégories feuilles (20)
SELECT ROW_NUMBER() OVER (ORDER BY k.code) - 1 AS rn, k.categorie_id, k.libelle
INTO #leaf
FROM dbo.Categorie AS k
WHERE NOT EXISTS (SELECT 1 FROM dbo.Categorie AS f WHERE f.parent_categorie_id = k.categorie_id);

-- ============================================================ 2. Produits (2 000) et historique des prix
RAISERROR(N'[2/10] Produits et historique des prix...', 0, 1) WITH NOWAIT;
SELECT n,
       CHECKSUM(NEWID()) & 2147483647 AS r_leaf,  CHECKSUM(NEWID()) & 2147483647 AS r_price, CHECKSUM(NEWID()) & 2147483647 AS r_tva,
       CHECKSUM(NEWID()) & 2147483647 AS r_seuil, CHECKSUM(NEWID()) & 2147483647 AS r_ret,   CHECKSUM(NEWID()) & 2147483647 AS r_chg,
       CHECKSUM(NEWID()) & 2147483647 AS r_cd,    CHECKSUM(NEWID()) & 2147483647 AS r_pc,    CHECKSUM(NEWID()) & 2147483647 AS r_alert,
       CHECKSUM(NEWID()) & 2147483647 AS r_stock
INTO #p0 FROM #N WHERE n <= @nProd;

;WITH a AS (
    SELECT p.n, l.categorie_id, l.libelle AS leaf_libelle,
           CONVERT(VARCHAR(40), CONCAT('ATL-', RIGHT(CONCAT('0000', p.n), 4))) AS sku,
           CONVERT(DECIMAL(12,2), ROUND(5 + 495 * POWER(CAST(p.r_price % 1000000 AS FLOAT) / 1000000.0, 3), 2)) AS price_init,
           CASE WHEN p.r_tva % 100 < 80 THEN CONVERT(DECIMAL(5,2), 20.00) WHEN p.r_tva % 100 < 95 THEN CONVERT(DECIMAL(5,2), 10.00) ELSE CONVERT(DECIMAL(5,2), 7.00) END AS tva,
           5 + p.r_seuil % 36 AS seuil,
           CONVERT(BIT, CASE WHEN p.r_ret % 100 < 3 THEN 0 ELSE 1 END) AS est_actif,
           CASE WHEN p.r_chg % 100 < 30 THEN 1 ELSE 0 END AS changed,
           60 + p.r_cd % 610 AS change_day,
           p.r_pc, p.r_alert, p.r_stock
    FROM #p0 AS p JOIN #leaf AS l ON l.rn = p.r_leaf % 20
)
SELECT a.n, a.categorie_id, a.leaf_libelle, a.sku, a.price_init, a.tva, a.seuil, a.est_actif, a.changed, a.change_day,
       CONVERT(DECIMAL(12,2), CASE WHEN a.changed = 0 THEN a.price_init
            WHEN ROUND(a.price_init * (0.85 + (a.r_pc % 40) / 100.0), 2) = a.price_init THEN a.price_init + 0.50
            ELSE ROUND(a.price_init * (0.85 + (a.r_pc % 40) / 100.0), 2) END) AS price_cur,
       CASE WHEN a.r_alert % 100 < 8 THEN a.r_stock % a.seuil ELSE a.seuil + 5 + a.r_stock % 196 END AS final_stock,
       CAST(NULL AS INT) AS produit_id
INTO #prod FROM a;

INSERT dbo.Produit (categorie_id, sku, designation, prix_ht_actuel, taux_tva_actuel, stock_disponible, seuil_alerte, est_actif)
SELECT categorie_id, sku, CONVERT(NVARCHAR(150), CONCAT(leaf_libelle, N' réf. ', RIGHT(CONCAT('0000', n), 4))), price_cur, tva, 0, seuil, est_actif
FROM #prod ORDER BY n;

UPDATE p SET produit_id = d.produit_id FROM #prod AS p JOIN dbo.Produit AS d ON d.sku = p.sku;
CREATE UNIQUE CLUSTERED INDEX ix_prod ON #prod (n);

INSERT dbo.HistoriquePrixProduit (produit_id, ancien_prix_ht, nouveau_prix_ht, date_effet, auteur)
SELECT produit_id, price_init, price_cur, DATEADD(HOUR, 9, DATEADD(DAY, change_day, @t0)), N'catalogue'
FROM #prod WHERE changed = 1 ORDER BY produit_id;

-- ============================================================ 3. Clients (10 000)
RAISERROR(N'[3/10] Clients...', 0, 1) WITH NOWAIT;
CREATE TABLE #fn (id INT PRIMARY KEY, v NVARCHAR(40) COLLATE DATABASE_DEFAULT NOT NULL);
INSERT #fn VALUES (0,N'Mohammed'),(1,N'Fatima'),(2,N'Ahmed'),(3,N'Khadija'),(4,N'Youssef'),(5,N'Salma'),(6,N'Omar'),(7,N'Imane'),(8,N'Hamza'),(9,N'Sara'),
                  (10,N'Anas'),(11,N'Meryem'),(12,N'Mehdi'),(13,N'Houda'),(14,N'Karim'),(15,N'Aya'),(16,N'Reda'),(17,N'Nadia'),(18,N'Ayoub'),(19,N'Zineb');
CREATE TABLE #ln (id INT PRIMARY KEY, v NVARCHAR(40) COLLATE DATABASE_DEFAULT NOT NULL);
INSERT #ln VALUES (0,N'Alaoui'),(1,N'Benani'),(2,N'El Idrissi'),(3,N'Tazi'),(4,N'Berrada'),(5,N'Chraibi'),(6,N'Lahlou'),(7,N'Bennis'),(8,N'Fassi'),(9,N'Amrani'),
                  (10,N'El Khatib'),(11,N'Benjelloun'),(12,N'Kettani'),(13,N'Skalli'),(14,N'Mansouri'),(15,N'Bouzid'),(16,N'Cherkaoui'),(17,N'Zahraoui'),(18,N'Naciri'),(19,N'Sebti');

SELECT n,
       CHECKSUM(NEWID()) & 2147483647 AS r_fn,  CHECKSUM(NEWID()) & 2147483647 AS r_ln,  CHECKSUM(NEWID()) & 2147483647 AS r_tel,
       CHECKSUM(NEWID()) & 2147483647 AS r_tel2, CHECKSUM(NEWID()) & 2147483647 AS r_st, CHECKSUM(NEWID()) & 2147483647 AS r_no,
       CHECKSUM(NEWID()) & 2147483647 AS r_j,   CHECKSUM(NEWID()) & 2147483647 AS r_ch,  CHECKSUM(NEWID()) & 2147483647 AS r_l,
       CHECKSUM(NEWID()) & 2147483647 AS r_a2,  CHECKSUM(NEWID()) & 2147483647 AS r_a3
INTO #c0 FROM #N WHERE n <= @nCli;

;WITH ca AS (
    SELECT c.n, f.v AS prenom, l.v AS nom,
           CASE WHEN c.r_st % 100 < 94 THEN 'Actif' WHEN c.r_st % 100 < 98 THEN 'Suspendu' ELSE 'Inactif' END AS statut,
           CASE WHEN c.r_no % 100 < 12 THEN 1 ELSE 0 END AS no_orders,
           CAST(FLOOR(700 * POWER(CAST(c.r_j % 1000000 AS FLOAT) / 1000000.0, 1.5)) AS INT) AS j0,
           c.r_ch, c.r_l, c.r_tel, c.r_tel2, c.r_a2, c.r_a3
    FROM #c0 AS c JOIN #fn AS f ON f.id = c.r_fn % 20 JOIN #ln AS l ON l.id = c.r_ln % 20
), cb AS (
    SELECT ca.*, CASE WHEN ca.statut <> 'Actif' AND ca.j0 > 540 THEN ca.j0 % 541 ELSE ca.j0 END AS j FROM ca
), cc AS (
    SELECT cb.*, CASE WHEN cb.statut <> 'Actif' THEN 1 WHEN cb.j <= 540 AND cb.r_ch % 100 < 35 THEN 1 ELSE 0 END AS churn FROM cb
)
SELECT cc.n, cc.statut, cc.no_orders, cc.j, cc.churn,
       CASE WHEN cc.churn = 1 THEN cc.j + CAST(FLOOR(CAST(cc.r_l % 1000000 AS FLOAT) / 1000000.0 * (540 - cc.j + 1)) AS INT) ELSE 729 END AS last_day,
       1 + CASE WHEN cc.r_a2 % 100 < 35 THEN 1 ELSE 0 END + CASE WHEN cc.r_a3 % 100 < 10 THEN 1 ELSE 0 END AS n_addr,
       CONVERT(NVARCHAR(254), LOWER(CONCAT(cc.prenom, N'.', REPLACE(cc.nom, N' ', N''), cc.n, N'@example.ma'))) AS email,
       cc.nom, cc.prenom,
       CASE WHEN cc.r_tel % 100 < 80 THEN CONVERT(VARCHAR(20), CONCAT('06', RIGHT(CONCAT('00000000', cc.r_tel2 % 100000000), 8))) END AS telephone,
       CAST(NULL AS INT) AS client_id
INTO #cli FROM cc;

INSERT dbo.Client (email, nom, prenom, telephone, statut_compte, date_creation)
SELECT email, nom, prenom, telephone, statut, DATEADD(DAY, j, @t0) FROM #cli ORDER BY n;
UPDATE c SET client_id = d.client_id FROM #cli AS c JOIN dbo.Client AS d ON d.email = c.email;
CREATE UNIQUE CLUSTERED INDEX ix_cli ON #cli (client_id);

-- ============================================================ 4. Adresses (1 à 3 par client)
RAISERROR(N'[4/10] Adresses...', 0, 1) WITH NOWAIT;
CREATE TABLE #city (id INT PRIMARY KEY, ville NVARCHAR(80) COLLATE DATABASE_DEFAULT NOT NULL, cp INT NOT NULL);
INSERT #city VALUES (0,N'Casablanca',20000),(1,N'Rabat',10000),(2,N'Marrakech',40000),(3,N'Fès',30000),(4,N'Tanger',90000),
                    (5,N'Agadir',80000),(6,N'Meknès',50000),(7,N'Oujda',60000),(8,N'Kénitra',14000),(9,N'Tétouan',93000);
CREATE TABLE #street (id INT PRIMARY KEY, v NVARCHAR(60) COLLATE DATABASE_DEFAULT NOT NULL);
INSERT #street VALUES (0,N'rue Mohammed V'),(1,N'avenue Hassan II'),(2,N'boulevard Zerktouni'),(3,N'rue des Orangers'),(4,N'avenue des FAR'),(5,N'rue Al Massira'),
                      (6,N'boulevard d''Anfa'),(7,N'rue Ibn Sina'),(8,N'avenue Mohammed VI'),(9,N'rue de Fès'),(10,N'boulevard Moulay Youssef'),(11,N'rue Oqba Ibn Nafii');

SELECT c.client_id, k.k,
       CHECKSUM(NEWID()) & 2147483647 AS r_city, CHECKSUM(NEWID()) & 2147483647 AS r_street, CHECKSUM(NEWID()) & 2147483647 AS r_num,
       CHECKSUM(NEWID()) & 2147483647 AS r_l2,   CHECKSUM(NEWID()) & 2147483647 AS r_cp
INTO #a0
FROM #cli AS c JOIN (VALUES (1), (2), (3)) AS k (k) ON k.k <= c.n_addr;

INSERT dbo.Adresse (client_id, ligne1, ligne2, code_postal, ville, pays, est_defaut)
SELECT a.client_id,
       CONVERT(NVARCHAR(120), CONCAT(1 + a.r_num % 150, N' ', s.v)),
       CASE WHEN a.r_l2 % 100 < 15 THEN CONVERT(NVARCHAR(120), CONCAT(N'Appartement ', 1 + a.r_l2 % 40)) END,
       CONVERT(VARCHAR(10), ct.cp + 10 * (a.r_cp % 10)), ct.ville, N'Maroc',
       CONVERT(BIT, CASE WHEN a.k = 1 THEN 1 ELSE 0 END)
FROM #a0 AS a
JOIN #city AS ct ON ct.id = CASE WHEN a.r_city % 100 < 30 THEN 0 WHEN a.r_city % 100 < 48 THEN 1 WHEN a.r_city % 100 < 60 THEN 2 WHEN a.r_city % 100 < 70 THEN 3
                                 WHEN a.r_city % 100 < 79 THEN 4 WHEN a.r_city % 100 < 86 THEN 5 WHEN a.r_city % 100 < 91 THEN 6 WHEN a.r_city % 100 < 95 THEN 7
                                 WHEN a.r_city % 100 < 98 THEN 8 ELSE 9 END
JOIN #street AS s ON s.id = a.r_street % 12
ORDER BY a.client_id, a.k;

SELECT adresse_id, client_id, ligne1, ligne2, code_postal, ville, pays,
       ROW_NUMBER() OVER (PARTITION BY client_id ORDER BY adresse_id) AS k
INTO #addrk FROM dbo.Adresse;
CREATE UNIQUE CLUSTERED INDEX ix_addrk ON #addrk (client_id, k);

-- ============================================================ 5. Commandes (100 000)
RAISERROR(N'[5/10] Commandes...', 0, 1) WITH NOWAIT;
SELECT client_id, j AS join_day, last_day, ROW_NUMBER() OVER (ORDER BY client_id) AS rk
INTO #elig FROM #cli WHERE no_orders = 0;
SELECT @M = COUNT(*) FROM #elig;
CREATE UNIQUE CLUSTERED INDEX ix_elig ON #elig (rk);

SELECT n,
       CHECKSUM(NEWID()) & 2147483647 AS r_cli,  CHECKSUM(NEWID()) & 2147483647 AS r_day,  CHECKSUM(NEWID()) & 2147483647 AS r_sec,
       CHECKSUM(NEWID()) & 2147483647 AS r_st,   CHECKSUM(NEWID()) & 2147483647 AS r_can,  CHECKSUM(NEWID()) & 2147483647 AS r_pay,
       CHECKSUM(NEWID()) & 2147483647 AS r_p1,   CHECKSUM(NEWID()) & 2147483647 AS r_part, CHECKSUM(NEWID()) & 2147483647 AS r_ref,
       CHECKSUM(NEWID()) & 2147483647 AS r_rt,   CHECKSUM(NEWID()) & 2147483647 AS r_prep, CHECKSUM(NEWID()) & 2147483647 AS r_exp,
       CHECKSUM(NEWID()) & 2147483647 AS r_car,  CHECKSUM(NEWID()) & 2147483647 AS r_tr1,  CHECKSUM(NEWID()) & 2147483647 AS r_tr2,
       CHECKSUM(NEWID()) & 2147483647 AS r_col,  CHECKSUM(NEWID()) & 2147483647 AS r_c2,   CHECKSUM(NEWID()) & 2147483647 AS r_can2,
       CHECKSUM(NEWID()) & 2147483647 AS r_rf,   CHECKSUM(NEWID()) & 2147483647 AS r_rop,  CHECKSUM(NEWID()) & 2147483647 AS r_nl,
       CHECKSUM(NEWID()) & 2147483647 AS r_adr,  CHECKSUM(NEWID()) & 2147483647 AS r_fact, CHECKSUM(NEWID()) & 2147483647 AS r_psp,
       CHECKSUM(NEWID()) & 2147483647 AS r_motif
INTO #o0 FROM #N WHERE n <= @nOrd;

-- choix du client (loi de puissance) parmi les clients qui commandent
SELECT o.*, e.client_id, e.join_day, e.last_day
INTO #o1
FROM #o0 AS o
JOIN #elig AS e ON e.rk = 1 + CAST(FLOOR(@M * POWER(CAST(o.r_cli % 1000000 AS FLOAT) / 1000000.0, 1.5)) AS INT);

SELECT o.n, o.client_id, o.r_adr, o.r_fact, o.r_motif,
       ots.order_ts, ag.age_d, st.final_status, cf.cancel_from, pd.paid,
       tp.t_pay, tp1.t_pay1, pr.partial, rf.refuse_attempt, trf.t_ref,
       tprep.t_prep, texp.t_exp, car.carrier, car.base_days, nc.n_colis,
       tr1.t_rec1, t2.t_exp2, t2b.t_rec2, tl.t_rec_last,
       tc.t_cancel, rf2.refund_status, rf2.t_refund_op,
       1 + o.r_nl % 6 AS n_lines,
       CONVERT(VARCHAR(40), CHOOSE(1 + o.r_psp % 3, 'CMI', 'PAYZONE', 'STRIPE')) AS psp,
       ROW_NUMBER() OVER (ORDER BY ots.order_ts, o.n) AS seq,
       CAST(NULL AS BIGINT) AS commande_id,
       CAST(NULL AS VARCHAR(20)) AS numero
INTO #ord
FROM #o1 AS o
CROSS APPLY (SELECT DATEADD(SECOND, 28800 + o.r_sec % 54000,
                    DATEADD(DAY, CAST(o.join_day + FLOOR((o.last_day - o.join_day + 1) * POWER(CAST(o.r_day % 1000000 AS FLOAT) / 1000000.0, 0.85)) AS INT), @t0)) AS order_ts) AS ots
CROSS APPLY (SELECT DATEDIFF(MINUTE, ots.order_ts, @now) / 1440 AS age_d) AS ag
CROSS APPLY (SELECT CASE
        WHEN ag.age_d >= 15 THEN CASE WHEN o.r_st % 100 < 88 THEN 'Livree' ELSE 'Annulee' END
        WHEN ag.age_d >= 8  THEN CASE WHEN o.r_st % 100 < 70 THEN 'Livree' WHEN o.r_st % 100 < 88 THEN 'Expediee' WHEN o.r_st % 100 < 94 THEN 'Preparee'
                                      WHEN o.r_st % 100 < 97 THEN 'Payee' ELSE 'Annulee' END
        WHEN ag.age_d >= 3  THEN CASE WHEN o.r_st % 100 < 5 THEN 'Expediee' WHEN o.r_st % 100 < 35 THEN 'Preparee' WHEN o.r_st % 100 < 75 THEN 'Payee'
                                      WHEN o.r_st % 100 < 90 THEN 'EnAttente' ELSE 'Annulee' END
        ELSE CASE WHEN o.r_st % 100 < 20 THEN 'Payee' WHEN o.r_st % 100 < 90 THEN 'EnAttente' ELSE 'Annulee' END END AS final_status) AS st
CROSS APPLY (SELECT CASE WHEN st.final_status <> 'Annulee' THEN CAST(NULL AS VARCHAR(10))
        WHEN ag.age_d < 3 THEN CASE WHEN o.r_can % 100 < 60 THEN 'EnAttente' ELSE 'Payee' END
        ELSE CASE WHEN o.r_can % 100 < 50 THEN 'EnAttente' WHEN o.r_can % 100 < 80 THEN 'Payee' ELSE 'Preparee' END END AS cancel_from) AS cf
CROSS APPLY (SELECT CASE WHEN st.final_status IN ('Payee', 'Preparee', 'Expediee', 'Livree') OR cf.cancel_from IN ('Payee', 'Preparee') THEN 1 ELSE 0 END AS paid) AS pd
CROSS APPLY (SELECT DATEADD(MINUTE, 20 + o.r_pay % 121, ots.order_ts) AS t_pay) AS tp
CROSS APPLY (SELECT DATEADD(MINUTE, 1 + o.r_p1 % 15, ots.order_ts) AS t_pay1) AS tp1
CROSS APPLY (SELECT CASE WHEN pd.paid = 1 AND o.r_part % 100 < 12 THEN 1 ELSE 0 END AS partial) AS pr
CROSS APPLY (SELECT CASE WHEN (pd.paid = 1 AND o.r_ref % 100 < 10) OR (st.final_status = 'EnAttente' AND o.r_ref % 100 < 5) THEN 1 ELSE 0 END AS refuse_attempt) AS rf
CROSS APPLY (SELECT DATEADD(MINUTE, 2 + o.r_rt % 17, ots.order_ts) AS t_ref) AS trf
CROSS APPLY (SELECT DATEADD(MINUTE, 360 + o.r_prep % 1441, tp.t_pay) AS t_prep) AS tprep
CROSS APPLY (SELECT DATEADD(MINUTE, 120 + o.r_exp % 1321, tprep.t_prep) AS t_exp) AS texp
CROSS APPLY (SELECT CONVERT(VARCHAR(30), CHOOSE(1 + o.r_car % 4, 'AMANA', 'CTM_MESSAGERIE', 'DHL_EXPRESS', 'ARAMEX')) AS carrier,
                    CHOOSE(1 + o.r_car % 4, 3, 2, 1, 2) AS base_days) AS car
CROSS APPLY (SELECT CASE WHEN st.final_status IN ('Expediee', 'Livree') AND ag.age_d >= 8 AND o.r_col % 100 < 15 THEN 2 ELSE 1 END AS n_colis) AS nc
CROSS APPLY (SELECT DATEADD(MINUTE, car.base_days * 1440 + o.r_tr1 % 1441, texp.t_exp) AS t_rec1) AS tr1
CROSS APPLY (SELECT DATEADD(MINUTE, 60 + o.r_c2 % 1381, texp.t_exp) AS t_exp2) AS t2
CROSS APPLY (SELECT DATEADD(MINUTE, car.base_days * 1440 + o.r_tr2 % 1441, t2.t_exp2) AS t_rec2) AS t2b
CROSS APPLY (SELECT CASE WHEN nc.n_colis = 2 AND t2b.t_rec2 > tr1.t_rec1 THEN t2b.t_rec2 ELSE tr1.t_rec1 END AS t_rec_last) AS tl
CROSS APPLY (SELECT CASE WHEN st.final_status = 'Annulee' THEN
        CASE WHEN DATEADD(MINUTE, 30 + o.r_can2 % 601, CASE cf.cancel_from WHEN 'EnAttente' THEN ots.order_ts WHEN 'Payee' THEN tp.t_pay ELSE tprep.t_prep END) > DATEADD(MINUTE, -1, @now)
             THEN DATEADD(MINUTE, -1, @now)
             ELSE DATEADD(MINUTE, 30 + o.r_can2 % 601, CASE cf.cancel_from WHEN 'EnAttente' THEN ots.order_ts WHEN 'Payee' THEN tp.t_pay ELSE tprep.t_prep END) END
        END AS t_cancel) AS tc
CROSS APPLY (SELECT CASE WHEN st.final_status = 'Annulee' AND pd.paid = 1 THEN
                    CASE WHEN o.r_rf % 100 < 80 AND DATEADD(MINUTE, 10 + o.r_rop % 291, tc.t_cancel) <= @now THEN 'Valide' ELSE 'EnAttente' END END AS refund_status,
                    CASE WHEN st.final_status = 'Annulee' AND pd.paid = 1 THEN
                    CASE WHEN o.r_rf % 100 < 80 AND DATEADD(MINUTE, 10 + o.r_rop % 291, tc.t_cancel) <= @now THEN DATEADD(MINUTE, 10 + o.r_rop % 291, tc.t_cancel)
                         ELSE DATEADD(SECOND, 30, tc.t_cancel) END END AS t_refund_op) AS rf2;

UPDATE #ord SET numero = CONVERT(VARCHAR(20), CONCAT('CMD-', YEAR(order_ts), '-', RIGHT(CONCAT('000000', seq), 6)));

INSERT dbo.Commande (client_id, adresse_livraison_id, adresse_facturation_id, numero_commande, date_commande, statut_commande, remboursement_requis,
                     snap_liv_ligne1, snap_liv_ligne2, snap_liv_code_postal, snap_liv_ville, snap_liv_pays,
                     snap_fact_ligne1, snap_fact_ligne2, snap_fact_code_postal, snap_fact_ville, snap_fact_pays)
SELECT o.client_id, al.adresse_id, af.adresse_id, o.numero, o.order_ts, o.final_status, 0,
       al.ligne1, al.ligne2, al.code_postal, al.ville, al.pays,
       af.ligne1, af.ligne2, af.code_postal, af.ville, af.pays
FROM #ord AS o
JOIN #cli AS c ON c.client_id = o.client_id
JOIN #addrk AS al ON al.client_id = o.client_id AND al.k = 1 + o.r_adr % c.n_addr
JOIN #addrk AS af ON af.client_id = o.client_id AND af.k = CASE WHEN o.r_fact % 100 < 70 THEN 1 + o.r_adr % c.n_addr ELSE 1 END
ORDER BY o.seq;

UPDATE o SET commande_id = c.commande_id FROM #ord AS o JOIN dbo.Commande AS c ON c.numero_commande = o.numero;
CREATE UNIQUE CLUSTERED INDEX ix_ord ON #ord (commande_id);

-- ============================================================ 6. Lignes de commande (> 300 000)
RAISERROR(N'[6/10] Lignes de commande...', 0, 1) WITH NOWAIT;
SELECT o.commande_id, o.order_ts, k.n AS k,
       CHECKSUM(NEWID()) & 2147483647 AS r_prod, CHECKSUM(NEWID()) & 2147483647 AS r_qty
INTO #l0 FROM #ord AS o JOIN #N AS k ON k.n <= o.n_lines;

;WITH x AS (
    SELECT l.commande_id, l.order_ts, l.k,
           1 + CAST(FLOOR(1900 * POWER(CAST(l.r_prod % 1000000 AS FLOAT) / 1000000.0, 3)) AS INT) AS prank,
           CASE WHEN l.r_qty % 100 < 55 THEN 1 WHEN l.r_qty % 100 < 80 THEN 2 WHEN l.r_qty % 100 < 92 THEN 3 WHEN l.r_qty % 100 < 97 THEN 4 ELSE 5 END AS qty
    FROM #l0 AS l
), y AS (
    SELECT x.*, ROW_NUMBER() OVER (PARTITION BY x.commande_id, x.prank ORDER BY x.k) AS dup FROM x
)
SELECT commande_id, order_ts, k, prank, qty INTO #l1 FROM y WHERE dup = 1;
CREATE CLUSTERED INDEX ix_l1 ON #l1 (commande_id, k);

INSERT dbo.LigneCommande (commande_id, produit_id, quantite, prix_unitaire_ht, taux_tva)
SELECT l.commande_id, p.produit_id, l.qty,
       CASE WHEN p.changed = 1 AND l.order_ts >= DATEADD(HOUR, 9, DATEADD(DAY, p.change_day, @t0)) THEN p.price_cur ELSE p.price_init END,
       p.tva
FROM #l1 AS l JOIN #prod AS p ON p.n = l.prank
ORDER BY l.commande_id, l.k;

SELECT @nLines = COUNT(*) FROM dbo.LigneCommande;
IF @nLines < 300000 RAISERROR(N'Volumétrie insuffisante : moins de 300 000 lignes de commande.', 16, 1);

SELECT commande_id, SUM(montant_ttc) AS total_ttc INTO #tot FROM dbo.LigneCommande GROUP BY commande_id;
CREATE UNIQUE CLUSTERED INDEX ix_tot ON #tot (commande_id);

-- ============================================================ 7. Livraisons
RAISERROR(N'[7/10] Livraisons...', 0, 1) WITH NOWAIT;
SELECT commande_id, carrier AS transporteur, 1 AS colis, t_exp AS d_exp,
       CASE WHEN final_status = 'Livree' OR n_colis = 2 THEN 'Recue' ELSE 'Expediee' END AS statut,
       CASE WHEN final_status = 'Livree' OR n_colis = 2 THEN t_rec1 END AS d_rec
INTO #liv FROM #ord WHERE final_status IN ('Expediee', 'Livree')
UNION ALL
SELECT commande_id, carrier, 2, t_exp2,
       CASE WHEN final_status = 'Livree' THEN 'Recue' ELSE 'Expediee' END,
       CASE WHEN final_status = 'Livree' THEN t_rec2 END
FROM #ord WHERE final_status IN ('Expediee', 'Livree') AND n_colis = 2;

INSERT dbo.Livraison (commande_id, transporteur, numero_suivi, statut_livraison, date_expedition, date_reception, auteur)
SELECT commande_id, transporteur,
       CONVERT(VARCHAR(60), CONCAT(LEFT(transporteur, 3), '-', RIGHT(CONCAT('00000000', ROW_NUMBER() OVER (ORDER BY d_exp, commande_id, colis)), 8))),
       statut, d_exp, d_rec, N'logistique'
FROM #liv ORDER BY d_exp, commande_id, colis;

-- ============================================================ 8. Paiements
RAISERROR(N'[8/10] Paiements et remboursements...', 0, 1) WITH NOWAIT;
SELECT x.commande_id, x.kind, x.type_op, x.statut, x.t_op, x.amount, x.auteur, x.psp
INTO #pay
FROM (
    SELECT o.commande_id, 1 AS kind, 'Encaissement' AS type_op, 'Valide' AS statut, o.t_pay AS t_op,
           CONVERT(DECIMAL(12,2), t.total_ttc) AS amount, N'site_web' AS auteur, o.psp
    FROM #ord AS o JOIN #tot AS t ON t.commande_id = o.commande_id WHERE o.paid = 1 AND o.partial = 0
    UNION ALL
    SELECT o.commande_id, 2, 'Encaissement', 'Valide', o.t_pay1, CONVERT(DECIMAL(12,2), ROUND(t.total_ttc * 0.6, 2)), N'site_web', o.psp
    FROM #ord AS o JOIN #tot AS t ON t.commande_id = o.commande_id WHERE o.paid = 1 AND o.partial = 1
    UNION ALL
    SELECT o.commande_id, 3, 'Encaissement', 'Valide', o.t_pay, CONVERT(DECIMAL(12,2), t.total_ttc - ROUND(t.total_ttc * 0.6, 2)), N'site_web', o.psp
    FROM #ord AS o JOIN #tot AS t ON t.commande_id = o.commande_id WHERE o.paid = 1 AND o.partial = 1
    UNION ALL
    SELECT o.commande_id, 4, 'Encaissement', 'Refuse', o.t_ref, CONVERT(DECIMAL(12,2), t.total_ttc), N'site_web', o.psp
    FROM #ord AS o JOIN #tot AS t ON t.commande_id = o.commande_id WHERE o.refuse_attempt = 1
    UNION ALL
    SELECT o.commande_id, 5, 'Remboursement', o.refund_status, o.t_refund_op, CONVERT(DECIMAL(12,2), t.total_ttc), N'service_client', o.psp
    FROM #ord AS o JOIN #tot AS t ON t.commande_id = o.commande_id WHERE o.final_status = 'Annulee' AND o.paid = 1
) AS x;

INSERT dbo.Paiement (commande_id, type_operation, statut_paiement, fournisseur_psp, reference_transaction, montant, date_operation, date_reglement, auteur)
SELECT commande_id, type_op, statut, psp,
       CONVERT(NVARCHAR(120), CONCAT(N'TX-', RIGHT(CONCAT('000000000', ROW_NUMBER() OVER (ORDER BY t_op, commande_id, kind)), 9))),
       amount, t_op,
       CASE WHEN statut = 'Valide' AND type_op = 'Encaissement'  AND DATEADD(DAY, 1, t_op) <= @now THEN DATEADD(DAY, 1, t_op)
            WHEN statut = 'Valide' AND type_op = 'Remboursement' AND DATEADD(DAY, 2, t_op) <= @now THEN DATEADD(DAY, 2, t_op) END,
       auteur
FROM #pay ORDER BY t_op, commande_id, kind;

-- remboursement à suivre tant que le prestataire n'a pas confirmé (RG-20)
UPDATE c SET remboursement_requis = 1
FROM dbo.Commande AS c
WHERE EXISTS (SELECT 1 FROM #pay AS p WHERE p.commande_id = c.commande_id AND p.type_op = 'Remboursement' AND p.statut = 'EnAttente');

-- ============================================================ 9. Historique des statuts
RAISERROR(N'[9/10] Historique des statuts...', 0, 1) WITH NOWAIT;
SELECT h.commande_id, h.anc, h.nou, h.t, h.auteur, h.motif
INTO #hist
FROM (
    SELECT commande_id, CAST(NULL AS VARCHAR(12)) AS anc, CAST('EnAttente' AS VARCHAR(12)) AS nou, order_ts AS t, CAST(N'site_web' AS NVARCHAR(128)) AS auteur, CAST(NULL AS NVARCHAR(200)) AS motif
    FROM #ord
    UNION ALL
    SELECT commande_id, 'EnAttente', 'Payee', t_pay, N'site_web', NULL FROM #ord WHERE paid = 1
    UNION ALL
    SELECT commande_id, 'Payee', 'Preparee', t_prep, N'logistique', NULL FROM #ord
    WHERE final_status IN ('Preparee', 'Expediee', 'Livree') OR (final_status = 'Annulee' AND cancel_from = 'Preparee')
    UNION ALL
    SELECT commande_id, 'Preparee', 'Expediee', t_exp, N'logistique', NULL FROM #ord WHERE final_status IN ('Expediee', 'Livree')
    UNION ALL
    SELECT commande_id, 'Expediee', 'Livree', t_rec_last, N'transporteur', NULL FROM #ord WHERE final_status = 'Livree'
    UNION ALL
    SELECT commande_id, cancel_from, 'Annulee', t_cancel, N'service_client',
           CONVERT(NVARCHAR(200), CHOOSE(1 + r_motif % 4, N'Annulation à la demande du client', N'Paiement non finalisé', N'Rupture de disponibilité', N'Adresse de livraison erronée'))
    FROM #ord WHERE final_status = 'Annulee'
) AS h;

INSERT dbo.HistoriqueStatutCommande (commande_id, ancien_statut, nouveau_statut, date_changement, auteur, motif)
SELECT commande_id, anc, nou, t, auteur, motif FROM #hist ORDER BY commande_id, t;

-- ============================================================ 10. Mouvements de stock et stock final
RAISERROR(N'[10/10] Mouvements de stock...', 0, 1) WITH NOWAIT;
SELECT p.n, p.produit_id, p.final_stock, COALESCE(d.dem, 0) AS dem
INTO #dem
FROM #prod AS p
LEFT JOIN (SELECT l.prank, SUM(l.qty) AS dem
           FROM #l1 AS l JOIN #ord AS o ON o.commande_id = l.commande_id
           WHERE o.final_status <> 'Annulee' GROUP BY l.prank) AS d ON d.prank = p.n;

-- stock initial : couvre toute la demande nette, plus le stock restant à la fin
INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite, date_mouvement, auteur)
SELECT produit_id, NULL, 'Reappro', dem + final_stock, DATEADD(DAY, -1, @t0), N'approvisionnement'
FROM #dem WHERE dem + final_stock > 0 ORDER BY produit_id;

INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite, date_mouvement, auteur)
SELECT p.produit_id, l.commande_id, 'Reservation', -l.qty, l.order_ts, N'site_web'
FROM #l1 AS l JOIN #prod AS p ON p.n = l.prank ORDER BY l.order_ts, l.commande_id;

INSERT dbo.MouvementStock (produit_id, commande_id, type_mouvement, delta_quantite, date_mouvement, auteur)
SELECT p.produit_id, l.commande_id, 'Restitution', l.qty, o.t_cancel, N'service_client'
FROM #l1 AS l JOIN #prod AS p ON p.n = l.prank JOIN #ord AS o ON o.commande_id = l.commande_id
WHERE o.final_status = 'Annulee' ORDER BY o.t_cancel, l.commande_id;

UPDATE pr SET stock_disponible = d.final_stock, date_maj = @now
FROM dbo.Produit AS pr JOIN #dem AS d ON d.produit_id = pr.produit_id;

-- ============================================================ Dates de création cohérentes
-- un client est créé avant sa première commande ; ses adresses à la même date
UPDATE c SET date_creation = DATEADD(MINUTE, -(60 + (CHECKSUM(NEWID()) & 2147483647) % 43200), f.first_ts)
FROM dbo.Client AS c JOIN (SELECT client_id, MIN(order_ts) AS first_ts FROM #ord GROUP BY client_id) AS f ON f.client_id = c.client_id;
UPDATE c SET date_creation = DATEADD(MINUTE, (CHECKSUM(NEWID()) & 2147483647) % 1051200, @t0)
FROM dbo.Client AS c WHERE NOT EXISTS (SELECT 1 FROM #ord AS o WHERE o.client_id = c.client_id);
UPDATE a SET date_creation = c.date_creation FROM dbo.Adresse AS a JOIN dbo.Client AS c ON c.client_id = a.client_id;

-- ============================================================ Contrôles
RAISERROR(N'Contrôles de cohérence...', 0, 1) WITH NOWAIT;
CREATE TABLE #chk (id INT IDENTITY(1,1), controle NVARCHAR(110) COLLATE DATABASE_DEFAULT, attendu VARCHAR(30) COLLATE DATABASE_DEFAULT, obtenu VARCHAR(30) COLLATE DATABASE_DEFAULT, verdict VARCHAR(6) COLLATE DATABASE_DEFAULT);

INSERT #chk SELECT N'Clients', '>= 10000', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) >= 10000, 'OK', 'ÉCHEC') FROM dbo.Client;
INSERT #chk SELECT N'Produits', '2000', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 2000, 'OK', 'ÉCHEC') FROM dbo.Produit;
INSERT #chk SELECT N'Catégories', '30', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 30, 'OK', 'ÉCHEC') FROM dbo.Categorie;
INSERT #chk SELECT N'Commandes', '>= 100000', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) >= 100000, 'OK', 'ÉCHEC') FROM dbo.Commande;
INSERT #chk SELECT N'Lignes de commande', '>= 300000', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) >= 300000, 'OK', 'ÉCHEC') FROM dbo.LigneCommande;
INSERT #chk SELECT N'Stock disponible = somme des mouvements (produits en écart)', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM dbo.Produit AS p WHERE p.stock_disponible <> (SELECT COALESCE(SUM(m.delta_quantite), 0) FROM dbo.MouvementStock AS m WHERE m.produit_id = p.produit_id);
INSERT #chk SELECT N'Commandes payées avec reste à payer non nul', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM api.v_commande_solde WHERE statut_commande IN ('Payee', 'Preparee', 'Expediee', 'Livree') AND reste_a_payer <> 0;
INSERT #chk SELECT N'Commandes avec remboursements validés > encaissements validés (RG-19)', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM (SELECT commande_id,
             SUM(CASE WHEN type_operation = 'Encaissement'  AND statut_paiement = 'Valide' THEN montant ELSE 0 END) AS enc,
             SUM(CASE WHEN type_operation = 'Remboursement' AND statut_paiement = 'Valide' THEN montant ELSE 0 END) AS remb
      FROM dbo.Paiement GROUP BY commande_id) AS t WHERE t.remb > t.enc;
INSERT #chk SELECT N'Statut de la commande différent du dernier statut historisé', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM dbo.Commande AS c
JOIN (SELECT commande_id, nouveau_statut, ROW_NUMBER() OVER (PARTITION BY commande_id ORDER BY date_changement DESC, hist_statut_id DESC) AS rn FROM dbo.HistoriqueStatutCommande) AS h
  ON h.commande_id = c.commande_id AND h.rn = 1
WHERE h.nouveau_statut <> c.statut_commande;
INSERT #chk SELECT N'Commandes expédiées ou livrées sans livraison (RG-17)', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM dbo.Commande AS c WHERE c.statut_commande IN ('Expediee', 'Livree') AND NOT EXISTS (SELECT 1 FROM dbo.Livraison AS l WHERE l.commande_id = c.commande_id);
INSERT #chk SELECT N'Commandes livrées avec un colis non reçu', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM dbo.Commande AS c WHERE c.statut_commande = 'Livree' AND EXISTS (SELECT 1 FROM dbo.Livraison AS l WHERE l.commande_id = c.commande_id AND l.statut_livraison <> 'Recue');
INSERT #chk SELECT N'Commandes passées avant la création du client', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM dbo.Commande AS o JOIN dbo.Client AS c ON c.client_id = o.client_id WHERE o.date_commande < c.date_creation;
INSERT #chk SELECT N'Comptes suspendus ou inactifs avec commande récente (moins de 6 mois)', '0', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) = 0, 'OK', 'ÉCHEC')
FROM dbo.Commande AS o JOIN dbo.Client AS c ON c.client_id = o.client_id
WHERE c.statut_compte <> 'Actif' AND o.date_commande >= DATEADD(MONTH, -6, @now);
INSERT #chk SELECT N'Produits jamais vendus (au moins 100 attendus)', '>= 100', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) >= 100, 'OK', 'ÉCHEC')
FROM dbo.Produit AS p WHERE NOT EXISTS (SELECT 1 FROM dbo.LigneCommande AS l WHERE l.produit_id = p.produit_id);
INSERT #chk SELECT N'Produits actifs sous leur seuil d''alerte (au moins 50 attendus)', '>= 50', CAST(COUNT(*) AS VARCHAR(30)), IIF(COUNT(*) >= 50, 'OK', 'ÉCHEC')
FROM api.v_stock_alerte;

RAISERROR(N'Terminé. Résultats ci-dessous.', 0, 1) WITH NOWAIT;

-- 1) Volumétrie par table
SELECT table_name, nb_lignes FROM (
    SELECT N'Client' AS table_name, COUNT(*) AS nb_lignes FROM dbo.Client UNION ALL
    SELECT N'Adresse', COUNT(*) FROM dbo.Adresse UNION ALL
    SELECT N'Categorie', COUNT(*) FROM dbo.Categorie UNION ALL
    SELECT N'Produit', COUNT(*) FROM dbo.Produit UNION ALL
    SELECT N'HistoriquePrixProduit', COUNT(*) FROM dbo.HistoriquePrixProduit UNION ALL
    SELECT N'Commande', COUNT(*) FROM dbo.Commande UNION ALL
    SELECT N'LigneCommande', COUNT(*) FROM dbo.LigneCommande UNION ALL
    SELECT N'HistoriqueStatutCommande', COUNT(*) FROM dbo.HistoriqueStatutCommande UNION ALL
    SELECT N'Paiement', COUNT(*) FROM dbo.Paiement UNION ALL
    SELECT N'Livraison', COUNT(*) FROM dbo.Livraison UNION ALL
    SELECT N'MouvementStock', COUNT(*) FROM dbo.MouvementStock) AS v ORDER BY nb_lignes DESC;

-- 2) Contrôles de cohérence
SELECT id, controle, attendu, obtenu, verdict FROM #chk ORDER BY id;
SELECT COUNT(*) AS nb_controles, SUM(IIF(verdict = 'OK', 1, 0)) AS nb_ok, SUM(IIF(verdict = 'OK', 0, 1)) AS nb_echecs FROM #chk;

-- 3) Distribution des statuts de commande
SELECT statut_commande, COUNT(*) AS nb_commandes,
       CONVERT(DECIMAL(5,1), 100.0 * COUNT(*) / SUM(COUNT(*)) OVER ()) AS pourcentage
FROM dbo.Commande GROUP BY statut_commande ORDER BY nb_commandes DESC;

-- 4) Concentration des ventes : part des lignes de commande portée par les produits les plus vendus
SELECT CONVERT(DECIMAL(5,1), 100.0 * SUM(CASE WHEN t.rang <= 10  THEN t.nb ELSE 0 END) / SUM(t.nb)) AS part_top10_produits_pct,
       CONVERT(DECIMAL(5,1), 100.0 * SUM(CASE WHEN t.rang <= 100 THEN t.nb ELSE 0 END) / SUM(t.nb)) AS part_top100_produits_pct
FROM (SELECT COUNT(*) AS nb, ROW_NUMBER() OVER (ORDER BY COUNT(*) DESC) AS rang FROM dbo.LigneCommande GROUP BY produit_id) AS t;

-- 5) Clients sans commande depuis 6 mois et clients n'ayant jamais commandé
SELECT SUM(CASE WHEN d.derniere IS NULL THEN 1 ELSE 0 END) AS clients_jamais_commande,
       SUM(CASE WHEN d.derniere < DATEADD(MONTH, -6, @now) THEN 1 ELSE 0 END) AS clients_inactifs_6_mois
FROM dbo.Client AS c LEFT JOIN (SELECT client_id, MAX(date_commande) AS derniere FROM dbo.Commande GROUP BY client_id) AS d ON d.client_id = c.client_id;
GO

-- Libération des tables temporaires
DROP TABLE IF EXISTS #N, #cat, #leaf, #p0, #prod, #fn, #ln, #city, #street, #c0, #cli, #a0, #addrk,
                     #elig, #o0, #o1, #ord, #l0, #l1, #tot, #liv, #pay, #hist, #dem, #chk;
GO
