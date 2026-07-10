# generate_ground_truth.py
import os
import pandas as pd
import numpy as np
from sqlalchemy import create_engine
from dotenv import load_dotenv

# Load environment variables
load_dotenv()
DB_URL = os.getenv("DATABASE_URL")
engine = create_engine(DB_URL)

def process_and_merge_timeseries():
    print("Loading historical datasets...")
    
    # 1. Load Rainfall (Primary Predictor)
    # Using Malabon historical rainfall. You can also combine this with Pacweld later.
    df_rain = pd.read_csv("data/Malabon_Historical_Rainfall.csv")
    df_rain['Date'] = pd.to_datetime(df_rain['Date'])
    
    # 2. Load Tide Data
    df_tide = pd.read_csv("data/Manila_Tide_Daily_Merged.csv")
    df_tide['Date'] = pd.to_datetime(df_tide['Date'])
    
    # 3. Load Tullahan River Level (Valenzuela Station as proxy for downstream Malabon)
    df_river = pd.read_csv("data/Tullahan River Valenzuela Water Level.csv")
    df_river = df_river.rename(columns={'Value [m]': 'River_Level_m'})
    
    # Clean River dates (handles mixed formats like MM/DD/YYYY and MM-DD-YYYY)
    df_river['Date'] = pd.to_datetime(df_river['Date'].str.replace('-', '/'), format='mixed', errors='coerce')

    print("Merging datasets on Date...")
    # Merge all dataframes on Date
    df_merged = pd.merge(df_rain, df_tide, on='Date', how='inner')
    df_merged = pd.merge(df_merged, df_river, on='Date', how='inner')
    
    # Handle missing values (forward fill then fill with 0)
    df_merged = df_merged.ffill().fillna(0)

    print("Applying Flood Domain Logic (Y-Variable Generation)...")
    
    # --- FLOOD SUSCEPTIBILITY LOGIC ---
    # Primary Predictor: Rainfall_mm
    # Amplifiers: Tide_Value and River_Level_m
    
    conditions = [
        # CLASS 2 (Red): Severe Rainfall OR (Moderate Rain + Extreme Tide + High River)
        (df_merged['Rainfall_mm'] > 50.0) | 
        ((df_merged['Rainfall_mm'] > 30.0) & (df_merged['Tide_Value'] > 2850) & (df_merged['River_Level_m'] > 12.5)),
        
        # CLASS 1 (Yellow): Moderate Rainfall OR (Light Rain + High Tide)
        (df_merged['Rainfall_mm'] > 15.0) | 
        ((df_merged['Rainfall_mm'] > 5.0) & (df_merged['Tide_Value'] > 2800))
    ]
    
    choices = [2, 1]
    
    # Default to 0 (Green/Low) if conditions aren't met
    df_merged['flood_class'] = np.select(conditions, choices, default=0)

    print("\n--- Target Class Distribution ---")
    print(df_merged['flood_class'].value_counts())
    
    # Push the ML-ready dataset to PostgreSQL
    print("\nPushing historical ground truth to PostgreSQL...")
    try:
        df_merged.to_sql('ml_historical_ground_truth', engine, if_exists='replace', index=False)
        print("Phase 2 Complete: ml_historical_ground_truth table successfully created!")
    except Exception as e:
        print(f"Database error: {e}")

if __name__ == "__main__":
    process_and_merge_timeseries()