# ingest_data.py
import os
import pandas as pd
import geopandas as gpd
from sqlalchemy import create_engine
from geoalchemy2 import Geometry, WKTElement
from dotenv import load_dotenv

# Load environment variables
load_dotenv()
DB_URL = os.getenv("DATABASE_URL")
engine = create_engine(DB_URL)

def ingest_spatial_dataset():
    print("Ingesting MalabonSpatialDataset.csv...")
    try:
        # Read the CSV
        df = pd.read_csv("data/MalabonSpatialDataset.csv")
        
        # Clean column names based on your requirements mapping
        df = df.rename(columns={
            'id': 'grid_id',
            'left': 'bbox_left', 'top': 'bbox_top', 
            'right': 'bbox_right', 'bottom': 'bbox_bottom',
            'Elev_1': 'elevation', 'Slp_1': 'slope', 'TWI_1': 'twi'
        })
        
        # ENGINEERING FIX: Strictly define the columns we want to keep. 
        # This prevents rogue columns like 'Var' from crashing the SQL insert.
        expected_columns = [
            'fid', 'grid_id', 'bbox_left', 'bbox_top', 'bbox_right', 
            'bbox_bottom', 'row_index', 'col_index', 'elevation', 
            'slope', 'twi', 'Longitude', 'Latitude'
        ]
        # Filter the dataframe to only include these expected columns
        df = df[[col for col in expected_columns if col in df.columns]]
        
        # Create PostGIS geometric points from Longitude and Latitude
        gdf = gpd.GeoDataFrame(
            df, 
            geometry=gpd.points_from_xy(df['Longitude'], df['Latitude']),
            crs="EPSG:4326" # Standard WGS84 coordinate system
        )
        
        # Convert geometry to Well-Known Text (WKT) for PostGIS ingestion
        gdf['geom'] = gdf['geometry'].apply(lambda x: WKTElement(x.wkt, srid=4326))
        gdf = gdf.drop(columns=['geometry', 'Longitude', 'Latitude'])
        
        # Push to database
        gdf.to_sql('spatial_grid_features', engine, if_exists='append', index=False,
                   dtype={'geom': Geometry('POINT', srid=4326)})
        print("Spatial dataset ingested successfully.")
        
    except Exception as e:
        print(f"Error ingesting spatial data: {e}")

def ingest_road_network():
    print("Ingesting malabon_road_network.geojson...")
    try:
        # Geopandas reads GeoJSON natively
        gdf = gpd.read_file("data/malabon_road_network.geojson")
        
        # Ensure correct Coordinate Reference System
        if gdf.crs is None or gdf.crs.to_string() != "EPSG:4326":
            gdf = gdf.to_crs("EPSG:4326")
            
        # Push directly to PostGIS
        gdf.to_postgis('malabon_road_network', engine, if_exists='replace', index=False)
        print("Road network ingested successfully.")
    except Exception as e:
        print(f"Error ingesting road network: {e}")

if __name__ == "__main__":
    print("Starting Phase 1 Ingestion Pipeline...")
    # Make sure you have created the schema in pgAdmin first
    ingest_spatial_dataset()
    ingest_road_network()
    
    # We will build out the time-series ingestion (Rainfall, Tide, River) 
    # as part of Phase 2 when we align dates to generate the Y-variable.
    print("Phase 1 Ingestion Complete.")