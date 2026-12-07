USE pharmacam;

-- Requête : Top 5 des produits les plus vendus (en quantité)
SELECT 
    p.nom_commercial AS Produit,
    SUM(lv.quantite) AS Quantite_Vendue,
    SUM(lv.quantite * lv.prix_unitaire) AS Chiffre_Affaires
FROM ligne_vente lv
JOIN lot l ON lv.lot_id = l.lot_id
JOIN produit p ON l.produit_id = p.produit_id
JOIN vente v ON lv.vente_id = v.vente_id
WHERE v.statut = 'VALIDEE'
GROUP BY p.produit_id, p.nom_commercial
ORDER BY Quantite_Vendue DESC
LIMIT 5;