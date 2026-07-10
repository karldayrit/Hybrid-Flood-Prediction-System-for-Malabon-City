# main.py
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel
from sqlalchemy import text
from sqlalchemy.ext.asyncio import create_async_engine
import pickle
import numpy as np
import math
import os
import requests
from datetime import datetime, timezone
from dotenv import load_dotenv

# Load Environment Variables
load_dotenv()

db_url_raw = os.getenv("DATABASE_URL")
if not db_url_raw:
    raise ValueError("DATABASE_URL not found in .env file.")
DB_URL = db_url_raw.replace("postgresql+psycopg", "postgresql+asyncpg")

engine = create_async_engine(DB_URL, echo=False)

app = FastAPI(
    title="Malabon Flood Prediction AI", 
    version="7.2.0 (Dynamic Percentage Edition)",
    description="High-speed GIS Backend with Live Marine APIs, Temporal Drainage Simulation, and Granular Risk Analytics."
)

print("Loading XGBoost V2 Model...")
try:
    with open("models/xgboost_flood_model_v2.pkl", "rb") as f:
        flood_model = pickle.load(f)
    print("XGBoost V2 Model loaded successfully.")
except Exception as e:
    print(f"CRITICAL ERROR: Failed to load model: {e}")
    flood_model = None

# ==========================================
# DATA SCHEMAS
# ==========================================

class WeatherInput(BaseModel):
    rainfall_mm: float  
    duration_hours: float = 12.0 
    elapsed_hours: float = 0.0   

class ClassifyInput(BaseModel):
    text: str

TIDE_CACHE = {
    "value": 1000.0,
    "last_fetched": None
}

# ==========================================
# HELPER: TEMPORAL DRAINAGE PHYSICS
# ==========================================
def calculate_temporal_hazard(base_hazard: int, elapsed_hours: float, twi: float, storm_total_mm: float) -> int:
    """
    Decays the hazard level based on time, topography, and STORM VOLUME.
    """
    if base_hazard == 0 or elapsed_hours <= 0.0:
        return base_hazard
        
    # Calibrate base drainage capacity based on TWI
    if twi >= 12.0:
        base_drainage_rate = 0.15 # Sinkholes drain very slowly
    elif twi >= 8.0:
        base_drainage_rate = 0.40 # Standard streets
    else:
        base_drainage_rate = 0.90 # Elevated ridges drain almost instantly
        
    # Volume-Based Drainage Throttling
    # Massive storms (e.g. 300mm+) overwhelm the drainage systems.
    # The higher the storm_total_mm, the closer the capacity factor gets to 0.
    system_capacity_factor = max(0.01, 1.0 - (storm_total_mm / 400.0))
    actual_drainage_rate = base_drainage_rate * system_capacity_factor
    
    # Exponential decay formula
    decay_factor = math.exp(-actual_drainage_rate * elapsed_hours * 0.1)
    decayed_hazard = float(base_hazard) * decay_factor
    
    return int(round(max(0, decayed_hazard)))

# ==========================================
# HELPER: LIVE MARINE API & HYDROLOGY
# ==========================================
def get_live_tide_and_river(storm_total_mm: float):
    global TIDE_CACHE
    current_time = datetime.now(timezone.utc)
    
    live_tide_mm = 1000.0 
    
    is_cache_valid = (
        TIDE_CACHE["last_fetched"] is not None and 
        (current_time - TIDE_CACHE["last_fetched"]).total_seconds() < 1800
    )

    if is_cache_valid:
        live_tide_mm = TIDE_CACHE["value"]
        print(f"🌊 Using Cached Tide: {live_tide_mm} mm")
    else:
        try:
            sg_api_key = os.getenv("STORMGLASS_API_KEY")
            
            if sg_api_key:
                print("📡 Fetching fresh tide data from Stormglass...")
                marine_url = "https://api.stormglass.io/v2/tide/sea-level/point?lat=14.58&lng=120.97"
                headers = {"Authorization": sg_api_key}
                
                resp = requests.get(marine_url, headers=headers, timeout=5)
                resp.raise_for_status() 
                
                data = resp.json()
                
                if 'data' in data and len(data['data']) > 0:
                    tide_m = data['data'][0]['sg'] 
                    if tide_m is not None:
                        live_tide_mm = (tide_m + 1.0) * 1000.0 
                        
                        TIDE_CACHE["value"] = live_tide_mm
                        TIDE_CACHE["last_fetched"] = current_time
                        
            else:
                print("WARNING: Missing STORMGLASS_API_KEY in .env. Using fallback tide.")

        except requests.exceptions.RequestException as e:
            print(f"Marine API Error (Quota/Network): {e}")
            if TIDE_CACHE["last_fetched"] is not None:
                live_tide_mm = TIDE_CACHE["value"]
                print("Using expired cache as emergency fallback.")
                
        except Exception as e:
            print(f"Marine Data Parsing Error: {e}")

    # Hydrological Routing
    base_river = 10.5
    rain_swell = (storm_total_mm / 10.0) * 0.05
    tide_backflow = (live_tide_mm / 1000.0) * 0.2 
    
    live_river_m = base_river + rain_swell + tide_backflow
    
    return round(live_tide_mm, 1), round(live_river_m, 2)

# ==========================================
# API ROUTES
# ==========================================

@app.get("/")
async def root():
    return {"status": "MALABON Flood AI Backend is Running smoothly."}

# ========================================================
# FETCH BARANGAY BOUNDARIES
# ========================================================
@app.get("/api/barangay_boundaries")
async def get_barangay_boundaries():
    spatial_query = text("""
        SELECT 
            barangay_name, 
            ST_AsGeoJSON(geom) as geometry,
            ST_Y(ST_Centroid(geom)) as center_lat,
            ST_X(ST_Centroid(geom)) as center_lng
        FROM malabon_barangays;
    """)

    try:
        async with engine.connect() as conn:
            result = await conn.execute(spatial_query)
            rows = result.fetchall()
            
            boundaries = []
            for row in rows:
                boundaries.append({
                    "barangay_name": row.barangay_name,
                    "geometry": row.geometry,
                    "center_lat": row.center_lat,
                    "center_lng": row.center_lng
                })
            
            return boundaries
    except Exception as e:
        print(f"Database Error in boundary fetch: {e}")
        raise HTTPException(status_code=500, detail=str(e))

@app.post("/classify")
async def classify_text(payload: ClassifyInput):
    headline = payload.text.lower()
    flood_class = 0
    severe_keywords = ["severe", "deep", "waist-deep", "chest-deep", "evacuate", "submerge", "massive", "impassable", "red warning", "devastating", "stranded", "overflow"]
    moderate_keywords = ["moderate", "ankle-deep", "gutter-deep", "yellow warning", "flooded", "heavy rain", "suspend", "tide", "flooding", "bagyo", "habagat", "baha"]

    if any(word in headline for word in severe_keywords):
        flood_class = 2
    elif any(word in headline for word in moderate_keywords):
        flood_class = 1
        
    return {"text": payload.text, "severity_label": flood_class}


@app.post("/predict_flood_map")
async def predict_flood_map(data: WeatherInput):
    if flood_model is None:
        raise HTTPException(status_code=500, detail="ML Model is not loaded.")

    hourly_rate = data.rainfall_mm
    storm_total_mm = hourly_rate * data.duration_hours 

    live_tide, live_river = get_live_tide_and_river(storm_total_mm)

    input_features = np.array([[storm_total_mm, live_tide, live_river]])
    base_hazard_class = int(flood_model.predict(input_features)[0])
    
    # ========================================================
    # 🚨 UPDATED QUERY: SPATIAL JOIN USING ST_Intersects 🚨
    # ========================================================
    spatial_query = text("""
        SELECT 
            s.street_id, 
            (SELECT b.barangay_name FROM malabon_barangays b WHERE ST_Intersects(s.geom, b.geom) LIMIT 1) as barangay,
            ST_AsGeoJSON(s.geom) as geometry, 
            s.elev, 
            s.twi
        FROM optimized_street_network s;
    """)

    final_map_payload = {
        "base_hazard": base_hazard_class,
        "telemetry": {
            "rainfall_mm": hourly_rate,        
            "storm_total_mm": storm_total_mm,  
            "live_tide_mm": live_tide,
            "live_river_m": live_river
        },
        "street_segments": []
    }

    try:
        async with engine.connect() as conn:
            result = await conn.execute(spatial_query)
            rows = result.fetchall()
            
            for row in rows:
                street_id = row.street_id
                geometry = row.geometry
                current_elev = row.elev if row.elev is not None else 1.5  
                current_twi = row.twi if row.twi is not None else 10.0    
                
                rain_threat = 0
                tide_threat = 0
                river_threat = 0

                # 🌧️ RAIN PHYSICS
                if hourly_rate >= 100.0 or storm_total_mm >= 300.0:
                    rain_threat = 2 
                elif hourly_rate >= 30.0 or storm_total_mm >= 150.0:
                    if current_elev <= 3.5 or current_twi >= 9.0:
                        rain_threat = 2  
                    else:
                        rain_threat = 1  
                elif hourly_rate >= 15.0 or storm_total_mm >= 80.0:
                    if current_elev <= 2.0 or current_twi >= 12.0:
                        rain_threat = 2
                    elif current_elev <= 3.0:
                        rain_threat = 1
                    else:
                        rain_threat = 0
                elif hourly_rate >= 7.5 or storm_total_mm >= 40.0:
                    if current_elev <= 1.5 or current_twi >= 13.0:
                        rain_threat = 1 
                    else:
                        rain_threat = 0
                else:
                    rain_threat = 0

               # 🌊 COMPOUND TIDE PHYSICS
                if live_tide >= 1900.0:
                    if current_elev <= 1.2: tide_threat = 2
                    elif current_elev <= 2.0: tide_threat = 1
                elif live_tide >= 1500.0:
                    if current_elev <= 1.2:
                        if storm_total_mm >= 20.0:
                            tide_threat = 2
                        else:
                            tide_threat = 1 
                    elif current_elev <= 2.0 and storm_total_mm >= 20.0:
                        tide_threat = 1
                elif live_tide >= 1200.0:
                    if current_elev <= 1.0 and storm_total_mm > 5.0: 
                        tide_threat = 1

                # 🏞️ RIVER PHYSICS
                if live_river >= 20.0:
                    river_threat = 2
                elif live_river >= 16.0:  
                    if current_elev <= 3.5:
                        river_threat = 2
                    elif current_elev <= 5.0:
                        river_threat = 1
                elif live_river >= 13.5: 
                    if current_elev <= 2.0 and current_twi >= 12.0:
                        river_threat = 2
                    elif current_elev <= 3.0:
                        river_threat = 1

                physics_hazard = max(rain_threat, tide_threat, river_threat)
                
                # The Dry-Day Protector
                if storm_total_mm <= 0.0:
                    street_hazard = physics_hazard
                else:
                    street_hazard = max(base_hazard_class, physics_hazard)

                # The Ridge Protector
                if current_elev >= 2.0 and storm_total_mm < 150.0:
                    street_hazard = rain_threat

                # 🧮 STEP 3: TEMPORAL DECAY
                final_street_hazard = calculate_temporal_hazard(
                    street_hazard, 
                    data.elapsed_hours, 
                    current_twi, 
                    storm_total_mm
                )

                # =========================================================
                # 🌊 CONTINUOUS PERCENTAGE ENGINE
                # =========================================================
                elev_buffer = max(1.0, current_elev)
                
                raw_rain_pct = min(100.0, (storm_total_mm / (60.0 * elev_buffer)) * 100.0)
                raw_tide_pct = min(100.0, (max(0, live_tide - 1100.0) / (400.0 * elev_buffer)) * 100.0)
                raw_river_pct = min(100.0, (max(0, live_river - 12.0) / (4.0 * elev_buffer)) * 100.0)

                system_capacity_factor = max(0.01, 1.0 - (storm_total_mm / 400.0))
                base_drainage_rate = 0.15 if current_twi >= 12.0 else (0.40 if current_twi >= 8.0 else 0.90)
                actual_drainage_rate = base_drainage_rate * system_capacity_factor
                decay_factor = math.exp(-actual_drainage_rate * data.elapsed_hours * 0.1)

                final_rain_pct = round(raw_rain_pct * decay_factor, 1) if storm_total_mm > 0 else 0.0
                final_tide_pct = round(raw_tide_pct * decay_factor, 1)
                final_river_pct = round(raw_river_pct * decay_factor, 1)

                final_map_payload["street_segments"].append({
                    "street_id": street_id,
                    "barangay": row.barangay,  # Fetched via the ST_Intersects subquery!
                    "geometry": geometry, 
                    "final_hazard_level": final_street_hazard,
                    "rain_threat": rain_threat,
                    "tide_threat": tide_threat,
                    "river_threat": river_threat,
                    "rain_risk_pct": final_rain_pct, 
                    "tide_risk_pct": final_tide_pct, 
                    "river_risk_pct": final_river_pct, 
                    "elevation": current_elev, 
                    "twi": current_twi
                })
                
        return final_map_payload

    except Exception as e:
        print(f"Database Query Error: {e}")
        raise HTTPException(status_code=500, detail=f"Database execution failed: {str(e)}")