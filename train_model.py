# train_model.py
import os
import pandas as pd
import numpy as np
import xgboost as xgb
from sklearn.ensemble import RandomForestClassifier
from sklearn.model_selection import train_test_split
from sklearn.metrics import (
    classification_report, accuracy_score, 
    precision_score, recall_score, f1_score, 
    confusion_matrix
)
from imblearn.over_sampling import SMOTE
from sqlalchemy import create_engine
from dotenv import load_dotenv
import pickle
import matplotlib.pyplot as plt
import seaborn as sns

# Load database
load_dotenv()
DB_URL = os.getenv("DATABASE_URL")
engine = create_engine(DB_URL)

def train_flood_models():
    print("Fetching historical ground truth from PostgreSQL...")
    df = pd.read_sql('SELECT * FROM ml_historical_ground_truth', engine)
    
    # Define Features (X) and Target (y)
    feature_cols = ['Rainfall_mm', 'Tide_Value', 'River_Level_m']
    X = df[feature_cols]
    y = df['flood_class']
    
    print("\nApplying SMOTE to handle class imbalance...")
    smote = SMOTE(random_state=42)
    X_resampled, y_resampled = smote.fit_resample(X, y)
    
    # Split into training and testing sets
    X_train, X_test, y_train, y_test = train_test_split(X_resampled, y_resampled, test_size=0.2, random_state=42)
    
    # Create directories for model outputs and documentation
    os.makedirs("models", exist_ok=True)
    os.makedirs("docs", exist_ok=True)
    
    print("\n--- Training Random Forest (For Feature Importance) ---")
    rf_model = RandomForestClassifier(n_estimators=100, random_state=42)
    rf_model.fit(X_train, y_train)
    
    # 1. GENERATE FEATURE IMPORTANCE PNG
    importances = rf_model.feature_importances_
    plt.figure(figsize=(8, 5))
    sns.barplot(x=importances, y=feature_cols, hue=feature_cols, palette='viridis', legend=False)
    plt.title('Feature Importance (Random Forest)')
    plt.xlabel('Importance Score')
    plt.ylabel('Features')
    plt.tight_layout()
    plt.savefig('docs/feature_importance.png', dpi=300)
    plt.close()
    print("-> Documentation created: docs/feature_importance.png")
        
    print("\n--- Training XGBoost (Production Classifier) ---")
    xgb_model = xgb.XGBClassifier(
        objective='multi:softmax', 
        num_class=3, 
        eval_metric='mlogloss',
        random_state=42
    )
    xgb_model.fit(X_train, y_train)
    
    # Evaluate XGBoost
    y_pred = xgb_model.predict(X_test)
    
    print("\n--- Comprehensive Evaluation Metrics ---")
    # Using 'weighted' average handles any remaining slight imbalances in test splits
    acc = accuracy_score(y_test, y_pred)
    prec = precision_score(y_test, y_pred, average='weighted')
    rec = recall_score(y_test, y_pred, average='weighted')
    f1 = f1_score(y_test, y_pred, average='weighted')
    
    print(f"Accuracy:  {acc:.4f} ({(acc*100):.2f}%)")
    print(f"Precision: {prec:.4f} ({(prec*100):.2f}%)")
    print(f"Recall:    {rec:.4f} ({(rec*100):.2f}%)")
    print(f"F1 Score:  {f1:.4f} ({(f1*100):.2f}%)")
    
    print("\nDetailed Classification Report:")
    print(classification_report(y_test, y_pred))
    
    # 2. GENERATE CONFUSION MATRIX PNG
    cm = confusion_matrix(y_test, y_pred)
    plt.figure(figsize=(7, 5))
    sns.heatmap(cm, annot=True, fmt='d', cmap='Blues', 
                xticklabels=['0 (Green/Low)', '1 (Yellow/Med)', '2 (Red/Severe)'], 
                yticklabels=['0 (Green/Low)', '1 (Yellow/Med)', '2 (Red/Severe)'])
    plt.title('XGBoost Flood Classification - Confusion Matrix')
    plt.xlabel('Predicted Hazard Class')
    plt.ylabel('Actual Hazard Class')
    plt.tight_layout()
    plt.savefig('docs/confusion_matrix.png', dpi=300)
    plt.close()
    print("-> Documentation created: docs/confusion_matrix.png")
    
    # Save the trained XGBoost model
    print("\nSaving XGBoost model to disk...")
    with open("models/xgboost_flood_model.pkl", "wb") as f:
        pickle.dump(xgb_model, f)
        
    print("Phase 3 Complete: Model trained, documented, and saved!")

if __name__ == "__main__":
    train_flood_models()